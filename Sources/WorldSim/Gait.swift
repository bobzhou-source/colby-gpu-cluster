import Foundation
import simd

/// Walking on two feet. A planted foot stays where it was put; the body tips over it like a stick stood on end, and the other foot is set down where it will catch the weight.
/// Nothing else carries a body along, so a push costs a step and a stop takes one.
struct Gait {
    /// Left and right sole, and where the swinging one was lifted.
    var left = SIMD2<Float>.zero, right = SIMD2<Float>.zero, from = SIMD2<Float>.zero
    /// Seconds into this step, and how long it lasts.
    var t: Float = 0, lasts: Float = 0.36
    /// The simulation step that last moved these feet: whoever was carried, thrown or indoors since stands on new ones.
    var seen: UInt32 = .max
    /// The foot that carries, 0 left, 1 right.
    var stance: UInt8 = 0, walking = false

    /// Over the ground: each sole, where the swinging one was lifted, the body, and where that was when the step began. All of it 0 on the level.
    var z = SIMD2<Float>.zero, fromZ: Float = 0, raise: Float = 0, raiseFrom: Float = 0
    /// The height of the body as last set by its feet: anything else that moved it has taken it off them.
    var top: Float = -.infinity
    /// Where the swinging foot is bound for, how high that is, and how far aside there is something better to stand on.
    var aim = SIMD2<Float>.zero, nudge = SIMD2<Float>.zero, aimZ: Float = 0
    /// Whose body each foot is on, -1 for the ground, and where that was; how far it has carried whoever stands on it.
    var on = SIMD2<Int32>(-1, -1), aimOn: Int32 = -1, wasLeft = SIMD2<Float>.zero, wasRight = SIMD2<Float>.zero, aimWas = SIMD2<Float>.zero, ride = SIMD2<Float>.zero

    /// Where the hips will be when the swinging foot comes down, and the spot it reaches from there on its way to something better.
    var hips = SIMD2<Float>.zero
    @inline(__always) var bound: SIMD2<Float> { guard nudge != .zero else { return aim }; let to = aim + nudge, d = to - hips, l = simd_length(d); return l > 0.24 ? hips + d / l * 0.24 : to }
    /// Reaches up a wall; goes over others on hands and feet; is higher than those below can hold. How many stand on it, and how far that bends its knees.
    var climbs = false, scrambles = false, loose = false, load: Float = 0, sag: Float = 0
    /// How far from under the hips a planted foot can be: shoved further, a body has to take a step.
    @inline(__always) static func tether(_ speed: Float) -> Float { max(0.21, min(leg, speed * 0.2)) }

    /// How fast a body goes up or down on its feet at most, a step of time: a foothold that is gone lets it down, not through.
    static let sinking: Float = 0.06

    @inline(__always) var isRaised: Bool { raise > 0 || z != .zero || aimZ > 0 }
    @inline(__always) func isFresh(_ step: UInt64) -> Bool { seen == UInt32(truncatingIfNeeded: step &- 1) }
    @inline(__always) func was(_ k: UInt8) -> SIMD2<Float> { k == 0 ? wasLeft : wasRight }
    @inline(__always) mutating func hold(_ k: UInt8, _ row: Int32, _ at: SIMD2<Float>) { on[Int(k)] = row; if k == 0 { wasLeft = at } else { wasRight = at } }
    mutating func level() { z = .zero; fromZ = 0; raise = 0; raiseFrom = 0; aimZ = 0; on = SIMD2(-1, -1); aimOn = -1; ride = .zero; nudge = .zero; climbs = false; scrambles = false; loose = false; top = -.infinity }

    /// The body rises over the foot that has it now, and comes down with the one that is set lower.
    private mutating func ascend() {
        guard isRaised || raiseFrom > 0 || fromZ > 0 else { return }
        // A foothold that is gone holds nobody up until the next step.
        let last = raise; defer { raise = min(raise, z.max() + 0.08); raise = max(last - Self.sinking, min(last + Self.sinking, raise)) }
        if walking {
            @inline(__always) func ease(_ u: Float) -> Float { let u = max(0, min(1, u)); return u * u * (3 - 2 * u) }
            let u = t / lasts, low = z[Int(stance)]
            raise = raiseFrom + (low - raiseFrom) * ease(u * 1.7) + min(0, aimZ - low) * 0.7 * ease(u * 2 - 1) }
        else { let low = z.min(); raise += (low + (z.max() - low) * 0.3 - raise) * 0.25; if raise < 0.003, z == .zero { raise = 0 }; raiseFrom = raise }
    }
    /// No longer on its feet: down onto what is beneath, `aimZ`.
    mutating func sink() { raise += max(-Self.sinking, min(Self.sinking, aimZ - raise)); if raise < 0.005 { level() } }
    /// How high the swinging sole is: over the higher of its two ends, and over what the other foot stands on as it passes.
    var swing: Float { guard walking else { return z[Int(1 - stance)] }; let u = min(1, t / lasts), s = u * u * (3 - 2 * u); let path = fromZ + (aimZ - fromZ) * (aimZ > fromZ ? min(1, s * 1.6) : max(0, s * 1.6 - 0.6)); return path + max(0, z[Int(stance)] - path) * min(1, 6 * u * (1 - u)) + lift }

    static let hip: Float = 0.42, gravity: Float = 4.2, tip = (gravity / hip).squareRoot(), width: Float = 0.11, reach: Float = 0.62, leg: Float = 0.31
    private static let over = cosh(tip * Frame.dt), rush = sinh(tip * Frame.dt)

    subscript(_ k: UInt8) -> SIMD2<Float> { get { k == 0 ? left : right } set { if k == 0 { left = newValue } else { right = newValue } } }
    /// 0...1 over two steps; the first half is spent on the left foot.
    var phase: Float { walking ? (Float(stance) + min(0.999, t / lasts)) / 2 : 0 }

    /// How far the swinging sole is off the ground: higher the longer the step.
    var lift: Float { guard walking else { return 0 }; let u = min(1, t / lasts); return 4 * u * (1 - u) * min(0.16, 0.05 + 0.14 * simd_distance(from, self[stance])) }

    static func time(_ speed: Float) -> Float { min(0.46, max(0.2, 0.36 * pow(0.8 / max(speed, 0.3), 0.45))) }

    mutating func stand(at p: SIMD2<Float>, facing: SIMD2<Float>) {
        let side = SIMD2(-facing.y, facing.x) * (Self.width / 2)
        // A figure facing +x has its left at -y.
        left = p - side; right = p + side; walking = false; t = 0
        z = SIMD2(repeating: raise); fromZ = raise; raiseFrom = raise; aimZ = 0; on = SIMD2(-1, -1); ride = .zero; nudge = .zero
    }

    private func nearest(_ q: SIMD2<Float>) -> SIMD2<Float> {
        let d = right - left
        return left + d * min(1, max(0, simd_dot(q - left, d) / max(simd_length_squared(d), 1e-5)))
    }

    /// Moves the weight for one step of the simulation. `want` is the velocity it is trying for, `ease` how many seconds it takes over getting there, `shoved` whether others push it about.
    mutating func step(_ p: inout SIMD2<Float>, _ v: inout SIMD2<Float>, want: SIMD2<Float>, facing: SIMD2<Float>, ease: Float = 0.3, shoved: Bool = false) {
        let dt = Frame.dt, speed = simd_length(want), side = SIMD2(-facing.y, facing.x)
        defer { ascend() }
        if ride != .zero { p += ride; from += ride; ride = .zero }
        if !walking {
            let falls = p + v / Self.tip, hold = nearest(falls)
            if speed < 0.05, simd_distance(falls, hold) < 0.12 {
                // Both feet carry: they push back until the weight rests between them.
                let aim = hold + ((left + right) / 2 - hold) * 0.3
                v += ((aim - p) * 36 - v * 12) * dt; p += v * dt
                return
            }
            walking = true; t = 0; lasts = Self.time(speed)
            // The foot on the side it falls to is the one that has to go.
            stance = simd_dot(want + v, side) > 0 ? 0 : 1; from = self[1 - stance]; aim = from; hips = p; aimZ = z[Int(1 - stance)]; fromZ = aimZ; raiseFrom = raise
        }
        // Exact over a step, so nothing creeps in however long one walks.
        let foot = self[stance], a = p - foot
        p = foot + a * Self.over + v * (Self.rush / Self.tip); v = a * (Self.tip * Self.rush) + v * Self.over; t += dt
        // Faster than it means to go, the leg braces against it, as hard as a shoe grips.
        let pace = simd_length(v), spare = pace - (speed * 1.3 + 0.2); if spare > 0 { v *= 1 - min(spare, Self.gravity * 0.8 * dt) / pace }
        // Slower, it pushes off, so a start or a turn does not wait for the body to topple. Steady walking never dips that low.
        if speed > 0.05 { let ahead = want / speed, short = speed * 0.85 - simd_dot(v, ahead); if short > 0 { v += ahead * min(short, min(Self.gravity, speed / ease) * dt) } }

        // Falling faster than the stride allows, the foot comes down sooner.
        let whole = Self.time(speed), e = exp(Self.tip * whole), lean = p + v / Self.tip - foot, far = simd_length(lean)
        let limit = max(Self.reach * 0.8, 1.15 * speed * whole * e / (e - 1))
        lasts = max(0.13, min(lasts, min(whole, max(t + dt, t + log(max(1, limit / max(far, 1e-3))) / Self.tip))))

        // Among those who shove, or up on others, a leg that is left behind lets go.
        if shoved || z[Int(stance)] > 0.12, t > 0.06, simd_distance(p, foot) > (z[Int(stance)] > 0.12 ? 0.21 : Self.tether(speed)) { lasts = min(lasts, max(t, 0.1)) }

        // Set down where the weight will be, behind it by what keeps the wished speed and to its own side.
        let out: Float = stance == 0 ? 1 : -1
        var to = foot + lean * exp(Self.tip * max(0, lasts - t)) - want * (whole / (e - 1)) + side * (out * Self.width / (1 + e))
        // No further from under the body than a leg is long: a hard push is caught in several short steps, not one lunge.
        let rest = Self.tip * max(0, lasts - t), under = foot + (p - foot) * cosh(rest) + v * (sinh(rest) / Self.tip)
        let d = to - under, l = simd_length(d); if l > Self.leg { to = under + d / l * Self.leg }
        aim = to; hips = under; to = bound
        let u = min(1, t / lasts); self[1 - stance] = from + (to - from) * (u * u * (3 - 2 * u))
        guard t >= lasts else { return }
        self[1 - stance] = to; z[Int(1 - stance)] = aimZ; hold(1 - stance, aimOn, aimWas)
        stance = 1 - stance; from = self[1 - stance]; fromZ = z[Int(1 - stance)]; raiseFrom = raise; aim = from; hips = p; aimZ = fromZ; nudge = .zero; t = 0; lasts = whole
        // Nobody stands in the splits: the last step brings the feet together.
        if speed < 0.05, case let apart = simd_distance(left, right), apart > 0.06, apart < 0.2 { let falls = p + v / Self.tip; if simd_distance(falls, nearest(falls)) < 0.1 { walking = false } }
    }
}

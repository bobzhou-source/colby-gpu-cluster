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
    }

    private func nearest(_ q: SIMD2<Float>) -> SIMD2<Float> {
        let d = right - left
        return left + d * min(1, max(0, simd_dot(q - left, d) / max(simd_length_squared(d), 1e-5)))
    }

    /// Moves the weight for one step of the simulation. `want` is the velocity it is trying for, `ease` how many seconds it takes over getting there.
    mutating func step(_ p: inout SIMD2<Float>, _ v: inout SIMD2<Float>, want: SIMD2<Float>, facing: SIMD2<Float>, ease: Float = 0.3) {
        let dt = Frame.dt, speed = simd_length(want), side = SIMD2(-facing.y, facing.x)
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
            stance = simd_dot(want + v, side) > 0 ? 0 : 1; from = self[1 - stance]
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

        // Set down where the weight will be, behind it by what keeps the wished speed and to its own side.
        let out: Float = stance == 0 ? 1 : -1
        var to = foot + lean * exp(Self.tip * max(0, lasts - t)) - want * (whole / (e - 1)) + side * (out * Self.width / (1 + e))
        // No further from under the body than a leg is long: a hard push is caught in several short steps, not one lunge.
        let rest = Self.tip * max(0, lasts - t), under = foot + (p - foot) * cosh(rest) + v * (sinh(rest) / Self.tip)
        let d = to - under, l = simd_length(d); if l > Self.leg { to = under + d / l * Self.leg }
        let u = min(1, t / lasts); self[1 - stance] = from + (to - from) * (u * u * (3 - 2 * u))
        guard t >= lasts else { return }
        self[1 - stance] = to; stance = 1 - stance; from = self[1 - stance]; t = 0; lasts = whole
        // Nobody stands in the splits: the last step brings the feet together.
        if speed < 0.05, case let apart = simd_distance(left, right), apart > 0.06, apart < 0.2 { let falls = p + v / Self.tip; if simd_distance(falls, nearest(falls)) < 0.1 { walking = false } }
    }
}

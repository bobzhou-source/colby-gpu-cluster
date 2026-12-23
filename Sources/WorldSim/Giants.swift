import simd
import VoxelEngine

/// A giant stands on two feet that stay where they were put. One swings at a time; the body rides between them.
struct Giant {
    enum Mood: UInt8 { case walk, sweep }
    var id: BodyID, foot: (SIMD3<Float>, SIMD3<Float>), from = SIMD3<Float>.zero, to = SIMD3<Float>.zero
    /// 0 left, 1 right; progress of the swing 0...1; which is off the ground.
    var side = 0, swing: Float = 1, heading: SIMD2<Float>
    var spot: Int, mood = Mood.walk, clock = 0, rest = 0, stuck = 0, walked: Float = 0
    /// Where it stood some steps ago: a giant that gets nowhere breaks what is in front of it.
    var mark = SIMD2<Float>.zero, tries = 0
    subscript(_ k: Int) -> SIMD3<Float> { get { k == 0 ? foot.0 : foot.1 } set { if k == 0 { foot.0 = newValue } else { foot.1 = newValue } } }
}

extension Life {
    /// Hips are 1.1 to each side; a step is 3.4 long and takes 0.9 s. Legs clear 1.5, water to the waist is no obstacle.
    static let hip: Float = 1.1, stride: Float = 3.4, stepTime: Float = 27, over: Float = 1.5, wade: Float = 9
    static let arms: Float = 6.5

    @discardableResult func awaken(_ w: CrowdWorld, _ kind: BodyKind, near at: SIMD3<Float>) -> BodyID? {
        guard giants.count < 8, let id = w.spawn(kind, near: at, spread: 6) else { return nil }
        let i = Int(id.index), c = w.store.columns, p = c.place[i], z = c.height[i]
        var g = Giant(id: id, foot: ([p.x - Self.hip, p.y, z], [p.x + Self.hip, p.y, z]), heading: [0, 1], spot: -1)
        for k in 0..<2 { g[k].z = w.solids.support([g[k].x, g[k].y, z + Self.over]).z }
        giants.append(g)
        return id
    }

    func stride(_ f: Frame, _ w: CrowdWorld) {
        let c = f.c
        for k in giants.indices {
            var g = giants[k]; let i = Int(g.id.index), kind = c.kind[i], mass = f.traits[Int(kind.rawValue)].mass
            guard c.generation[i] == g.id.generation else { continue }
            if g.rest > 0 { g.rest -= 1 }
            if g.mood == .sweep { sweep(f, w, &g, i, kind) }
            else if g.swing < 1 {
                // The foot travels in an arc high enough for what it passes over.
                g.swing = min(1, g.swing + 1 / Self.stepTime)
                let t = g.swing, s = t * t * (3 - 2 * t), lift = 4 * t * (1 - t) * max(1.4, max(g.from.z, g.to.z) - min(g.from.z, g.to.z) + 0.8)
                var p = g.from + (g.to - g.from) * s; p.z += lift; g[g.side] = p
                if g.swing >= 1 { g[g.side] = g.to; land(f, w, g, mass, kind); g.side = 1 - g.side }
            } else if g.rest == 0, let foe = quarry(f, g, i, kind) {
                g.heading = simd_normalize(g.heading * 0.3 + foe * 0.7 + SIMD2(1e-5, 0)); g.mood = .sweep; g.clock = 36
            } else { plan(f, w, &g, i, kind) }
            // The body follows its feet: where they are is where the weight is.
            let a = g[0], b = g[1], middle = SIMD2(a.x + b.x, a.y + b.y) / 2, was = c.place[i], next = was + (middle - was) * 0.12
            c.velocity[i] = (next - was) / Frame.dt; c.place[i] = next
            let low = g.swing < 1 ? g[1 - g.side].z : min(a.z, b.z); c.height[i] += (low - c.height[i]) * 0.12
            g.walked += simd_distance(next, was); f.turn(i, g.heading, 0.08)
            c.stride[i] = UInt16(truncatingIfNeeded: Int((Float(g.side) + (g.swing < 1 ? g.swing : 0)) * 32767))
            let level = f.solids.water(at: next)
            c.posture[i] = g.mood == .sweep ? .striking : (level.map { $0 > c.height[i] + 0.5 } ?? false ? .wading : (g.swing < 1 ? .walking : .standing))
            giants[k] = g
        }
    }

    /// Down comes the foot: whoever is under it is crushed, whoever is near is thrown.
    private func land(_ f: Frame, _ w: CrowdWorld, _ g: Giant, _ mass: Float, _ kind: BodyKind) {
        let p = g.to, at = SIMD2(p.x, p.y)
        // The golem treads carefully: it is on the city's side.
        let gentle = kind == .golem
        if gentle { w.impulse(at: p, radius: 2.5, strength: 1.5) } else { blast(w, at: p, radius: 7, strength: 8) }; w.note(.step(at: p, mass: mass))
        f.grid.near(at, 1) { j in
            guard f.traits[Int(f.c.kind[j].rawValue)].mass < 100, f.c.posture[j] != .dead, abs(f.c.height[j] - p.z) < 1, simd_distance(f.c.place[j], at) < 0.9, !gentle || side(f, j) == 1 else { return true }
            hurt(f, w, j, 260, push: .zero, .crush); return true
        }
        if f.solids.water(at: at).map({ $0 > p.z + 0.2 }) ?? false { w.note(.splash(at: p)) }
    }

    /// Choose where the next foot goes: straight on if it can stand there and the body fits, else a little aside, else break the way.
    private func plan(_ f: Frame, _ w: CrowdWorld, _ g: inout Giant, _ i: Int, _ kind: BodyKind) {
        let c = f.c, p = c.place[i], z = c.height[i]
        if g.spot < 0 || g.spot >= w.spotCount || simd_distance(p, SIMD2(w.spots[g.spot].at.x, w.spots[g.spot].at.y)) < 5 { g.spot = errand(f, w, p, kind); if g.spot < 0 { return } }
        let goal = SIMD2(w.spots[g.spot].at.x, w.spots[g.spot].at.y), straight = simd_normalize(goal - p + SIMD2(1e-4, 0))
        // People's streets where there are any; across the bay and over rubble, the straight line.
        let streets = f.solids.water(at: p) == nil ? f.paths.heading(from: [p.x, p.y, z], goal: w.spots[g.spot].goal, size: .person) : nil
        let aim = streets.flatMap { $0 == .zero ? nil : $0 } ?? straight
        g.heading = simd_normalize(g.heading * 0.35 + aim * 0.65 + SIMD2(1e-5, 0))
        g.tries += 1
        if g.tries >= 5 { if simd_distance(p, g.mark) < 3.5, kind == .kaiju { smash(f, w, SIMD3(p.x, p.y, z), aim) }; g.mark = p; g.tries = 0 }
        let stand = g[1 - g.side], out: Float = g.side == 0 ? 1 : -1
        // Off the streets there is no way round to look for: what stands there is walked over or broken.
        for t in [0, 0.35, -0.35, 0.7, -0.7, 1.1, -1.1] as [Float] where abs(t) < 0.4 || streets != nil {
            let way = SIMD2(g.heading.x * cos(t) - g.heading.y * sin(t), g.heading.x * sin(t) + g.heading.y * cos(t)), left = SIMD2(-way.y, way.x)
            for far in [Self.stride, Self.stride * 0.55] {
                let q = SIMD2(stand.x, stand.y) + way * far * 0.5 + left * (2 * Self.hip * out)
                guard let sole = footing(f, q, stand.z) else { continue }
                let body = (q + SIMD2(stand.x, stand.y)) / 2
                guard fits(f, body, min(sole, stand.z)) else { continue }
                begin(&g, SIMD3(q.x, q.y, sole), way); return
            }
        }
        // Nothing fits. What stands ahead has to go.
        g.stuck += 1
        if g.stuck % 24 == 1 { smash(f, w, SIMD3(p.x, p.y, z), g.heading) }
        // Whatever cannot be broken is walked away from.
        if g.stuck > 150 { g.stuck = 0; g.spot = errand(f, w, p, kind); g.heading = -g.heading }
    }
    private func begin(_ g: inout Giant, _ to: SIMD3<Float>, _ way: SIMD2<Float>) { g.from = g[g.side]; g.to = to; g.swing = 0; g.stuck = 0; g.heading = way }

    /// Height a sole comes to rest at, or nil where the drop, the rise or the depth is too much. Four corners and the middle must agree.
    private func footing(_ f: Frame, _ q: SIMD2<Float>, _ z: Float) -> Float? {
        guard q.x > f.ground.low.x + 2, q.y > f.ground.low.y + 2, q.x < f.ground.low.x + Float(f.ground.width) * 0.5 - 2, q.y < f.ground.low.y + Float(f.ground.depth) * 0.5 - 2 else { return nil }
        var top = -Float.infinity, bottom = Float.infinity
        for d in [SIMD2<Float>(0, 0), [0.5, 0.5], [-0.5, 0.5], [0.5, -0.5], [-0.5, -0.5]] {
            let s = f.solids.support([q.x + d.x, q.y + d.y, z + Self.over + 0.4]).z
            top = max(top, s); bottom = min(bottom, s)
            // Inside something taller than a step the answer is the asked height itself.
            if f.solids.isSolid([q.x + d.x, q.y + d.y, z + Self.over + 0.45]) { return nil }
        }
        return top <= z + Self.over && top > z - Self.wade && top - bottom < 1 ? top : nil
    }

    /// Thighs, trunk and shoulders: is there room for them between the houses?
    private func fits(_ f: Frame, _ p: SIMD2<Float>, _ z: Float) -> Bool {
        f.solids.press(on: [p.x, p.y, z + Self.over + 0.5], radius: 1.4, height: 8) == nil
    }

    /// One blow opens a gap as wide as the giant in whatever stands ahead.
    private func smash(_ f: Frame, _ w: CrowdWorld, _ at: SIMD3<Float>, _ way: SIMD2<Float>) {
        let left = SIMD2(-way.y, way.x); var seen: (InstanceID, InstanceID, InstanceID) = (.max, .max, .max), n = 0
        for h in [Float(1), 2.5, 5, 8] { for s in [Float(0), 1.6, -1.6] {
            let a = SIMD3(at.x + left.x * s, at.y + left.y * s, at.z + h)
            guard let hit = f.solids.trace(from: a, to: a + SIMD3(way.x, way.y, 0) * 4.5), hit.instance != .max, hit.instance != seen.0, hit.instance != seen.1, hit.instance != seen.2, n < 3 else { continue }
            if n == 0 { seen.0 = hit.instance } else if n == 1 { seen.1 = hit.instance } else { seen.2 = hit.instance }; n += 1
            let c = SIMD2(at.x, at.y) + way * 3
            cut(hit.instance, .box(low: [c.x - 2.6, c.y - 2.6, at.z + 0.3], high: [c.x + 2.6, c.y + 2.6, at.z + 10.5], char: false))
        } }
        if n > 0 { w.note(.strike(at: at + SIMD3(way.x * 3, way.y * 3, 4), force: 8)); blast(w, at: at + SIMD3(way.x * 3, way.y * 3, 0), radius: 4.5, strength: 5) }
    }

    /// The densest foes in reach, as a direction. The golem never swings where the living stand.
    private func quarry(_ f: Frame, _ g: Giant, _ i: Int, _ kind: BodyKind) -> SIMD2<Float>? {
        let c = f.c, p = c.place[i]; var pull = SIMD2<Float>.zero, foes = 0, friends = 0
        f.grid.near(p, Self.arms) { j in
            guard j != i, c.posture[j] != .dead, f.traits[Int(c.kind[j].rawValue)].mass < 100 else { return true }
            let d = c.place[j] - p, l = simd_length(d); guard l < Self.arms, l > 0.5 else { return true }
            if (side(f, j) == 1) == (kind == .golem) { foes += 1; pull += d / l } else if kind == .golem { friends += 1 }
            return true
        }
        guard foes >= 6, friends == 0, simd_length(pull) > 0.5 else { return nil }
        return simd_normalize(pull)
    }

    /// Arm back for 18 steps, contact, follow through. One arc in front is swept clear.
    private func sweep(_ f: Frame, _ w: CrowdWorld, _ g: inout Giant, _ i: Int, _ kind: BodyKind) {
        g.clock -= 1
        if g.clock == 18 {
            let c = f.c, p = c.place[i], z = c.height[i], left = SIMD2(-g.heading.y, g.heading.x)
            f.grid.near(p, Self.arms) { j in
                guard j != i, c.posture[j] != .dead, f.traits[Int(c.kind[j].rawValue)].mass < 100, kind != .golem || side(f, j) == 1 else { return true }
                let d = c.place[j] - p, l = simd_length(d)
                guard l < Self.arms, simd_dot(d, g.heading) > 0.15 * l, abs(c.height[j] - z) < 3 else { return true }
                let way = (g.heading + left * 0.8) * 4.5
                hurt(f, w, j, 110, push: way * 0.6, .crush); launch(f, j, way, 2.2)
                return true
            }
            w.note(.strike(at: [p.x + g.heading.x * 4, p.y + g.heading.y * 4, z + 1], force: 6)); w.alarm(at: p, fear: 60, noise: 60)
        }
        if g.clock <= 0 { g.mood = .walk; g.rest = 60 }
    }

    /// The kaiju goes where the people are, the golem to where the horde is thickest.
    private func errand(_ f: Frame, _ w: CrowdWorld, _ p: SIMD2<Float>, _ kind: BodyKind) -> Int {
        var best = -1, worth: Float = -1
        for k in 0..<w.spotCount {
            let s = SIMD2(w.spots[k].at.x, w.spots[k].at.y), d = simd_distance(p, s), m = f.mood.at(s).value
            let v = (kind == .golem ? m.z : w.spots[k].crowd) / (20 + d); if d > 12, v > worth { worth = v; best = k }
        }
        return best
    }

    /// A giant fills its space, so the crowd parts for it by its own law.
    func shadow(_ d: DensityField.View, _ c: Columns) {
        let r = 5
        for g in giants {
            let i = Int(g.id.index), p = c.place[i], v = c.velocity[i], (m, _) = d.locate(p), x = m % d.width, y = m / d.width
            for b in max(0, y - r)...min(d.depth - 1, y + r) { for a in max(0, x - r)...min(d.width - 1, x + r) {
                let q = d.low + (SIMD2(Float(a), Float(b)) + 0.5) * Footing.cell, s = max(0, 1 - simd_distance_squared(q, p) / 6)
                d.cells[b * d.width + a] += SIMD4(1, v.x, v.y, 0) * (5 * s * s)
            } }
        }
    }
}

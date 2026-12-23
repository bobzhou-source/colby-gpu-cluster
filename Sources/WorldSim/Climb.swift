import simd
import VoxelEngine

// Up the wall, hand over hand, when somebody hides on the roof. Whoever is hit up there loses his hold and may take others along.

extension Life {
    /// Units a second, how high the horde climbs, and how much faster it goes over the backs of those at the foot.
    static let climbing: Float = 0.9, highest: Float = 14, heap: Float = 1.8

    /// At the foot of a wall with prey on the roof behind it: begins to climb. `into` points at the wall.
    func scale(_ f: Frame, _ w: CrowdWorld, _ i: Int, _ foot: SIMD3<Float>, _ into: SIMD2<Float>) -> Bool {
        let c = f.c, p = c.place[i], z = c.height[i]
        guard draw(f, i, 21) % 3 == 0, !minds[i].has(Mind.arms) else { return false }
        // The first roof cell behind the face of the wall; a parapet may stand between.
        for far: Float in [0.35, 0.7, 1.05] {
            let q = SIMD2(foot.x, foot.y) + into * far, n = w.footing.highNode(f.ground.cellOf(q)); guard n >= 0, f.ground.clear[n] >= 60 else { continue }
            let top = Float(f.ground.z[n]); guard top > z + 1, top < z + Self.highest, let k = w.roofs.over(n), f.roofs.prey[k] > 0 else { return false }
            // Straight up in the open, with no balcony overhead.
            guard f.solids.trace(from: [p.x, p.y, z + 0.6], to: [p.x, p.y, top + 0.7]) == nil else { return false }
            order(f, i, .zero); c.flags[i].insert(.limp); c.posture[i] = .climbing; c.velocity[i] = .zero; f.turn(i, into, 1)
            minds[i].act = .climb; minds[i].post = [top, z]; c.goal[i] = RoofView.goal(k); c.seat[i] = Seat.none
            return true
        }
        return false
    }

    /// One step further up. Nobody climbs through the one above.
    func haul(_ f: Frame, _ w: CrowdWorld, _ i: Int) {
        let c = f.c, p = c.place[i], z = c.height[i], top = minds[i].post.x, k = RoofView.roof(c.goal[i]); var blocked = false, below = 0
        f.grid.near(p, 0.3) { j in
            guard j != i, c.posture[j] != .dead, simd_distance_squared(c.place[j], p) < 0.09 else { return true }
            let d = c.height[j] - z
            if minds[j].act == .climb, d > 0 || d == 0 && j < i, d < 0.62 { blocked = true }
            if d <= 0 { below += 1 }
            return true
        }
        // Whoever hid up there is gone: no reason to go on.
        guard f.roofs.prey[k] > 0 else { drop(f, i, .zero); return }
        guard !blocked else { return }
        let onBacks = below > 1 && z - minds[i].post.y < 1.2
        c.height[i] = z + Self.climbing * (onBacks ? Self.heap : 1) * Frame.dt; c.stride[i] &+= 1300
        guard c.height[i] > top - 0.15 else { return }
        // Over the edge, if there is floor behind it.
        let into = f.facing(i)
        for far: Float in [0.5, 0.75, 1, 1.3, 1.6] { let q = p + into * far, n = w.footing.highNode(f.ground.cellOf(q))
            guard n >= 0, abs(Float(f.ground.z[n]) - top) < 0.3, f.ground.clearance(q, Float(f.ground.z[n])).d >= Frame.room else { continue }
            c.place[i] = q; c.height[i] = Float(f.ground.z[n]); c.flags[i].remove(.limp); minds[i].post = q
            dismiss(f, i); c.posture[i] = .rising; c.timer[i] = 10; return }
        drop(f, i, .zero)
    }

    /// Loses his hold, and one in two of those right below goes with him.
    func drop(_ f: Frame, _ i: Int, _ push: SIMD2<Float>) {
        let c = f.c, p = c.place[i], z = c.height[i], out = -f.facing(i)
        func let_go(_ j: Int, _ push: SIMD2<Float>) { minds[j].act = .none; c.goal[j] = Store.none; c.flags[j].remove([.limp, .ordered]); launch(f, j, (push + out * 0.9) * f.traits[Int(c.kind[j].rawValue)].mass, 0.3) }
        let_go(i, push)
        f.grid.near(p, 0.45) { j in
            if j != i, minds[j].act == .climb, RoofView.isUp(c.goal[j]), c.height[j] < z, c.posture[j] != .dead, simd_distance_squared(c.place[j], p) < 0.2, draw(f, j, 22) & 1 == 0 { let_go(j, .zero) }
            return true
        }
    }

    /// Killed on the wall: the body comes off it.
    func slip(_ f: Frame, _ i: Int) {
        let c = f.c; c.goal[i] = Store.none; c.velocity[i] -= f.facing(i) * 1.7
        if dollCount == Self.maxDolls { c.height[i] = f.solids.support([c.place[i].x, c.place[i].y, c.height[i] + 0.3]).z }
    }

    /// Once a step, in row order: the people of a roof the horde has come up to run from it, and a horde that finds nobody up there any
    /// more goes back down the short way.
    func roofs(_ f: Frame) {
        let c = f.c; guard tally.horde > 0 else { return }
        for i in 0..<f.rows where RoofView.isUp(c.goal[i]) && c.flags[i].contains(.alive) && c.posture[i] != .dead && c.flags[i].isDisjoint(with: [.limp, .airborne, .stray]) {
            let k = RoofView.roof(c.goal[i])
            if side(f, i) == 1 {
                guard minds[i].act == .none, c.posture[i] != .down, c.posture[i] != .rising else { continue }
                if f.roofs.prey[k] == 0 { if f.step % 30 == 0 { c.goal[i] = Store.none; c.flags[i].remove(.ordered); c.flags[i].insert(.stray) } } else { chase(f, i) }
            } else if !Self.isArmed(c.kind[i]), minds[i].act == .none, c.posture[i] != .down, c.posture[i] != .rising {
                if f.roofs.horde[k] > 0, flee(f, i) { continue }
                if c.flags[i].contains(.ordered) { c.flags[i].remove([.ordered, .lingering]); c.wish[i] = .zero; c.timer[i] = 0; c.posture[i] = .standing }
            }
        }
    }

    /// No paths lead about on a roof: straight at the nearest of the living up there.
    private func chase(_ f: Frame, _ i: Int) {
        guard (f.step &+ UInt64(i)) & 3 == 0 else { return }
        let c = f.c, p = c.place[i], z = c.height[i]; var near: Float = 12, best = -1
        f.grid.near(p, 12) { j in
            guard side(f, j) != 1, Self.isPerson(c.kind[j]), c.posture[j] != .dead, abs(c.height[j] - z) < 0.6 else { return true }
            let d = simd_distance(p, c.place[j]); if d < near { near = d; best = j }
            return true
        }
        guard best >= 0, near > 0.05 else { order(f, i, .zero); return }
        let way = (c.place[best] - p) / near; order(f, i, way * f.traits[Int(c.kind[i].rawValue)].pace); f.turn(i, way, 0.4); c.posture[i] = .walking
    }

    /// As far as the roof goes, and over the edge when there is nowhere left. False when none of the horde is near.
    private func flee(_ f: Frame, _ i: Int) -> Bool {
        let c = f.c, p = c.place[i], z = c.height[i]; var away = SIMD2<Float>.zero, nearest: Float = 4
        f.grid.near(p, 4) { j in
            guard side(f, j) == 1, c.posture[j] != .dead, abs(c.height[j] - z) < 0.6 else { return true }
            let d = p - c.place[j], l = simd_length(d); if l < 4 { nearest = min(nearest, l); if l > 0.01 { away += d / (l * l) } }
            return true
        }
        guard nearest < 4 else { return false }
        let l = simd_length(away), wall = f.ground.clearance(p, z), run = f.traits[Int(c.kind[i].rawValue)].run; away = l > 1e-4 ? away / l : f.facing(i)
        // Cornered at the edge: some jump, and land hard but alive.
        if nearest < 1.3, wall.d < 0.7, draw(f, i, 23) % 100 < 3 {
            let out = -wall.away, over = p + out * (wall.d + 0.5)
            if f.solids.trace(from: [p.x, p.y, z + 0.5], to: [over.x, over.y, z + 0.5]) == nil, f.solids.support([over.x, over.y, z + 0.3]).z < z - 0.6 {
                c.goal[i] = Store.none; c.seat[i] = Seat.none; c.flags[i].remove(.ordered); launch(f, i, out * 1.7 * f.traits[Int(c.kind[i].rawValue)].mass, f.traits[Int(c.kind[i].rawValue)].mass); return true
            }
        }
        // Along the edge rather than against it.
        if wall.d < 0.9, simd_dot(away, wall.away) < 0 {
            let along = SIMD2(-wall.away.y, wall.away.x); away = simd_normalize(along * (simd_dot(away, along) >= 0 ? 1 : -1) + wall.away * 0.3) }
        order(f, i, away * run); c.posture[i] = .running; c.flags[i].remove(.lingering); return true
    }
}

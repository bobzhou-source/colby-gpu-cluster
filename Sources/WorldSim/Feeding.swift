import simd
import VoxelEngine

/// The horde eats. Whoever has no living prey close by gathers around the nearest fallen, two to five to a body, kneels and
/// tears at it; living prey, a round close by or a blow brings them back up.
///
/// A fallen body needs neither aim nor nerves, so of its mind `heat` counts the bites towards the next level, `burst` says
/// whether it has been dragged off yet, and `post` is where to.
extension Life {
    /// How far a meal is worth walking for; bites to a level, one every fourth step from each mouth.
    static let whiff: Float = 6, mouthfuls: UInt8 = 20
    private static let undecided: UInt8 = 0, settled: UInt8 = 1, hauled: UInt8 = 2

    /// How many find room at one body, two to five.
    static func places(_ id: BodyID) -> Int { 2 + Int(Keyed.mix(UInt64(id.index) << 32 | UInt64(id.generation)) >> 40 & 3) }

    /// Whether anyone living is within five steps. The counts of the cells around say so at once nearly everywhere.
    private func prowls(_ f: Frame, _ p: SIMD2<Float>, _ z: Float) -> Bool {
        var any = false; map.search(p, 1, rings: 1) { _, _ in any = true; return false }
        guard any else { return false }; any = false
        f.grid.near(p, 4.5) { j in
            any = f.c.flags[j].contains(.alive) && Self.isPerson(f.c.kind[j]) && f.c.posture[j] != .dead && f.c.posture[j] != .working && side(f, j) != 1 && abs(f.c.height[j] - z) < 2
            return !any
        }
        return any
    }

    /// The nearest free mouth for each fallen body that still wants one. One at a time, so they come up one after the other.
    func invite(_ f: Frame) {
        let c = f.c
        for k in 0..<busyCount { let j = Int(busy[k])
            guard minds[j].act == .dead, (f.step &+ UInt64(j)) & 7 == 0, minds[j].doll == Store.none, side(f, j) != 1, c.velocity[j] == .zero else { continue }
            let p = c.place[j], z = c.height[j]; guard !prowls(f, p, z) else { continue }
            var have = 0, best = -1, near = Self.whiff, hauler = false
            f.grid.near(p, Self.whiff) { i in
                guard i != j, side(f, i) == 1, minds[i].generation == c.generation[i] else { return true }
                if minds[i].act == .feeding { if Int(minds[i].target) == j { have += 1; if minds[j].target == Int32(i) { hauler = true } }; return true }
                guard minds[i].act == .none, !minds[i].has(Mind.legs), minds[i].marks & Mind.arms != Mind.arms, abs(c.height[i] - z) < 0.6, c.posture[i] != .down, c.posture[i] != .rising,
                      c.flags[i].isDisjoint(with: [.airborne, .stray, .limp, .fighting]) else { return true }
                let d = simd_distance(p, c.place[i]); if d < near { near = d; best = i }
                return true
            }
            if minds[j].burst == Self.hauled, !hauler { minds[j].burst = Self.settled }
            guard best >= 0, have < Self.places(f.id(j)) else { continue }
            watch(f, best, j); begin(f, best, .feeding, 0)
        }
    }

    /// One of them: on its way, pulling, looking up, or eating.
    func feed(_ f: Frame, _ w: CrowdWorld, _ i: Int) {
        let c = f.c, j = Int(minds[i].target), p = c.place[i]
        minds[i].suppression -= min(minds[i].suppression, 2)
        guard j >= 0, c.generation[j] == minds[i].targetGeneration, c.flags[j].contains(.alive), minds[j].act == .dead, !c.flags[i].contains(.fighting), minds[i].suppression < 120,
              (f.step &+ UInt64(i)) & 7 != 0 || !prowls(f, p, c.height[i]) else { leave(f, i); return }
        let to = c.place[j] - p, far = simd_length(to)
        guard far < Self.whiff + 3, abs(c.height[j] - c.height[i]) < 0.8 else { leave(f, i); return }
        if minds[j].burst == Self.hauled, minds[j].target == Int32(i) { haul(f, w, i, j); return }
        // Not on top of it: each stays on the side it came from. Once down it stays down while its arms still reach,
        // or the least nudge from the crowd would have it up and walking again.
        if far > (c.posture[i] == .feeding ? 0.55 : 0.4) { order(f, i, to / far * min(1.1, 0.3 + (far - 0.4) * 3)); c.posture[i] = .walking; f.turn(i, to, 0.4); return }
        order(f, i, .zero); c.posture[i] = .feeding; if far > 0.03 { f.turn(i, to, 0.4) }
        if minds[j].burst == Self.undecided { minds[j].burst = Self.settled; if draw(f, j, 14) % 3 == 0 { drag(f, i, j, away: far > 0.03 ? -to / far : f.facing(i)) } }
        if minds[i].clock > 0 { return }      // Looking up.
        let r = draw(f, i, 15)
        if minds[i].suppression > 40 || r % 110 == 0 { minds[i].clock = 12 + UInt8(r >> 20 & 15); return }
        c.stride[i] &+= 1500
        if r >> 8 & 31 == 0 { minds[i].bleed(1) }
        guard (f.step &+ UInt64(i)) & 3 == 0 else { return }
        minds[j].heat += 1
        if minds[j].heat >= Self.mouthfuls { minds[j].heat = 0; minds[j].eat(); minds[j].bleed(2) }
    }

    /// Up from the meal, back to the hunt.
    private func leave(_ f: Frame, _ i: Int) { dismiss(f, i); minds[i].target = -1; minds[i].clock = 0; f.c.posture[i] = .standing }

    /// Two or three units, if the ground allows it.
    private func drag(_ f: Frame, _ i: Int, _ j: Int, away: SIMD2<Float>) {
        let c = f.c, p = c.place[j], z = c.height[j], n = f.ground.node(f.ground.cellOf(p + away * 2.6), z), q = p + away * (1.8 + Float(draw(f, j, 13) % 8) * 0.1)
        guard n >= 0, f.ground.clear[n] > 100, f.solids.trace(from: [p.x, p.y, z + 0.35], to: [p.x + away.x * 2.6, p.y + away.y * 2.6, Float(f.ground.z[n]) + 0.35]) == nil else { return }
        minds[j].burst = Self.hauled; minds[j].post = q; watch(f, j, i)
    }
    /// Backwards, with the body on the ground behind it. What it leaves behind is told as wounds, so a smear follows.
    private func haul(_ f: Frame, _ w: CrowdWorld, _ i: Int, _ j: Int) {
        let c = f.c, p = c.place[i], to = minds[j].post - c.place[j], left = simd_length(to), rope = p - c.place[j], l = simd_length(rope)
        // There, or drawn past it: nobody circles the exact spot.
        guard left > 0.15, l < 1.2, simd_dot(to, rope) > 0 else { minds[j].burst = Self.settled; return }
        order(f, i, to / left * 0.6); c.posture[i] = .walking; if l > 0.05 { f.turn(i, -rope, 0.4) }
        guard l > 0.36 else { return }
        let q = c.place[j] + rope / l * (l - 0.36), n = f.ground.node(f.ground.cellOf(q), c.height[j])
        guard n >= 0, f.ground.clearance(q, c.height[j]).d >= Frame.bare else { minds[j].burst = Self.settled; return }
        c.place[j] = q; c.height[j] = Float(f.ground.z[n]); f.turn(j, rope, 0.2)
        if f.step % 5 == 0 { remark(w, .wound(f.id(j), at: SIMD3(q.x, q.y, c.height[j] + 0.05), along: [0, 0, -1], force: 0.2, cause: .bite), 130) }
    }
}

extension CrowdWorld {
    /// Whether somebody belongs to a machine one can walk into.
    func hasDoor(_ i: Int) -> Bool { let k = Int(store.columns.home[i]); return k < staff.count && staff[k].door >= 0 }
}

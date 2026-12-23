import simd
import VoxelEngine

// Roofs while there is a fight: a door with room above it is a refuge, and some soldiers fire from up there.

extension Seat {
    /// Running to a door to hide on its roof, and there.
    static let shelter = UInt16.max - 4, atShelter = UInt16.max - 5
}

extension Frame {
    /// Will somebody at `p` be in at this door well before the horde is?
    @inline(__always) func reaches(_ p: SIMD2<Float>, _ k: Int) -> Bool {
        let at = SIMD2(spots[k].at.x, spots[k].at.y); return dread.at(at, spots[k].at.z).far > min(Dread.heard, 4 + 0.8 * simd_distance(at, p)) }
    /// The nearest door with a free place on its roof, no more frightening than here and near enough to make it. `away`: from the
    /// horde, if it is near; no door towards it will do.
    func shelter(_ p: SIMD2<Float>, _ z: Float, fear: Float, _ away: SIMD2<Float>) -> UInt16? {
        var best = -1, near: Float = 30
        for k in 0..<spotCount { let h = Int(spots[k].home); guard h >= 0 else { break }      // Doors come first.
            guard roofs.room[h] > 0, spots[k].fear <= fear else { continue }
            let at = SIMD2(spots[k].at.x, spots[k].at.y), d = simd_distance(at, p)
            if d < near, d < 3 || simd_dot(at - p, away) > -0.1 * d, reaches(p, k) { near = d; best = k } }
        return best >= 0 && way(p, z, spots[best].goal) != nil ? UInt16(best) : nil
    }
    /// Is something going on down there, or up here? What the horde leaves in the air counts only while there is one.
    @inline(__always) func isAlarmed(_ p: SIMD2<Float>) -> Bool { let m = mood.here(p); return m.x > 0.2 || (dread.isThere && m.z > 0.02) }

    /// Hidden on a roof: down low, now and then up for a look, and some wave for help.
    func hide(_ i: Int, _ p: SIMD2<Float>, _ posture: inout Posture) {
        let r = keyed.bits(i, c.generation[i], step >> 6, .linger) % 100, m = mood.at(p), toward = SIMD2(m.dx.z, m.dy.z)
        posture = r < 72 ? .seated : r < 92 ? .standing : .striking
        if r >= 72, simd_length_squared(toward) > 1e-10 { turn(i, toward, 0.4) }
        if r >= 92 { c.stride[i] &+= 5000 }
    }
}

extension CrowdWorld {
    /// Out of the building again by the door below.
    func goDown(_ i: Int, _ roof: Int) {
        let c = store.columns, v = footing.view; guard staff[roof].door >= 0 else { if c.home[i] != Store.none { goIn(i) }; return }
        let at = spots[staff[roof].door].at, n = v.node(v.cellOf([at.x, at.y]), at.z); guard n >= 0 else { if c.home[i] != Store.none { goIn(i) }; return }
        stepOut(i, at: [at.x, at.y], Float(v.z[n])); c.goal[i] = Store.none; c.seat[i] = Seat.none
    }
}

extension Sides {
    /// Of a hundred soldiers, how many go up on a roof when there is one with a view.
    static let above: UInt64 = 12

    /// Places near the edge of a roof from where a door of the horde can be fired at.
    func lookOut(_ w: CrowdWorld, _ doors: [SIMD3<Float>]) {
        lookouts.removeAll(keepingCapacity: true); let v = w.roofs.view
        for k in w.staff.indices where v.count[k] > 0 && w.staff[k].door >= 0 && lookouts.count < 48 {
            var here = 0
            for s in 0..<Int(v.count[k]) where here < 8 && lookouts.count < 48 { let p = v.place(UInt16(k), UInt16(s))!; guard p.out != .zero else { continue }
                for d in doors.prefix(8) { let far = simd_distance(SIMD2(d.x, d.y), p.at)
                    guard far > 5, far < 23, w.solids.trace(from: [p.at.x, p.at.y, p.z + Arm.muzzle], to: d + SIMD3(0, 0, 0.42)) == nil else { continue }
                    lookouts.append(SIMD2(UInt16(k), UInt16(s))); here += 1; break } }
        }
    }
    /// A new soldier at a free one of them.
    func post(_ w: CrowdWorld, _ kind: BodyKind, _ r: UInt64) -> BodyID? {
        guard !lookouts.isEmpty, (r >> 16) % 100 < Self.above else { return nil }
        let l = lookouts[Int((r >> 24) % UInt64(lookouts.count))]
        guard !w.roofs.isTaken(Int(l.x), Int(l.y)), let p = w.roofs.view.place(l.x, l.y), let id = w.dress(w.store.spawn(kind, at: p.at, height: p.z)) else { return nil }
        w.roofs.take(Int(l.x), Int(l.y)); let c = w.store.columns, i = Int(id.index)
        c.goal[i] = RoofView.goal(Int(l.x)); c.seat[i] = l.y; w.frame.turn(i, p.out, 1); return id
    }
    /// The horde is elsewhere now, or gone: those on the roofs come down by the door.
    func comeDown(_ w: CrowdWorld) {
        let c = w.store.columns
        for i in 0..<w.store.rows where RoofView.isUp(c.goal[i]) && c.home[i] == Store.none && c.flags[i].contains(.alive) && c.posture[i] != .dead && Life.isArmed(c.kind[i]) {
            w.goDown(i, RoofView.roof(c.goal[i])); w.life.stay(w.frame, i) }
    }
}

extension Life {
    /// A soldier who has just come to where he is.
    func stay(_ f: Frame, _ i: Int) { letGo(f, i); minds[i].act = .none; minds[i].squad = Store.none; minds[i].post = f.c.place[i]; f.c.flags[i].insert([.holding, .ordered]) }

    /// One on a roof keeps his place there and belongs to no squad: he fires, ducks and reloads.
    func hold(_ f: Frame, _ i: Int) {
        let c = f.c, act = minds[i].act
        guard act == .none || act == .reload, c.flags[i].isDisjoint(with: [.airborne, .stray, .limp]), c.posture[i] != .down, c.posture[i] != .rising else { return }
        let n = f.ground.node(f.ground.cellOf(c.place[i]), c.height[i])
        guard n >= 0, f.ground.high[n] else { c.goal[i] = Store.none; c.seat[i] = Seat.none; minds[i].post = c.place[i]; return }    // Thrown off, or the roof is gone.
        let arm = Arm.of(c.kind[i])
        if act == .none, minds[i].magazine == 0 || target(f, i) == nil && minds[i].magazine < arm.magazine * 2 / 3 { minds[i].act = .reload; minds[i].clock = UInt8(arm.reload); minds[i].burst = 0 }
        order(f, i, .zero); minds[i].stoop = minds[i].act == .reload || minds[i].suppression > 110 || minds[i].cooldown > 5 ? 1 : 0
        if c.posture[i] == .running || c.posture[i] == .walking { c.posture[i] = .standing }
    }
}

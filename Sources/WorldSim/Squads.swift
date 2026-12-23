import simd
import VoxelEngine

/// Up to eight who fight together: 48 bytes without gaps. Everything they do follows from where they belong, where the threat
/// is, how close it is, and who of them is reloading.
struct Squad {
    /// Where they were told to stand, where they stand now, which way they expect trouble, and the sum used to find their middle.
    var home = SIMD2<Float>.zero, anchor = SIMD2<Float>.zero, front = SIMD2<Float>.zero, middle = SIMD2<Float>.zero
    var threat: Float = .infinity
    var count: UInt16 = 0, side: UInt8 = 0, reloading: UInt8 = 0
    /// Steps left of the present bound, whose half moves now (2: everybody), how pressed they are, and how many have somebody in
    /// their sights; that is counted for the measured sides only.
    var bound: UInt16 = 0, half: UInt8 = 0, flanked: UInt8 = 0, moves: UInt16 = 0, seeing: UInt16 = 0
}

extension Life {
    static let squadSize: UInt16 = 8

    func command(_ f: Frame, _ sides: Sides) {
        let c = f.c
        for s in 0..<squadCount { squads[s].count = 0; squads[s].reloading = 0; squads[s].middle = .zero; squads[s].seeing = 0 }
        for k in 0..<armedCount {
            let i = Int(armed[k]), s = Int(minds[i].squad)
            guard s < squadCount else { continue }
            // Lost touch on the march: join whoever is near.
            if sides.isAwake, sides.group(i, c.generation[i]) != nil {
                if simd_distance(c.place[i], squads[s].anchor) > 12 { minds[i].squad = Store.none; continue }
                if target(f, i) != nil { squads[s].seeing += 1 }
            }
            squads[s].count += 1; squads[s].middle += c.place[i]; if minds[i].act == .reload { squads[s].reloading += 1 }
        }
        for k in 0..<armedCount where minds[Int(armed[k])].squad == Store.none && !RoofView.isUp(c.goal[Int(armed[k])]) { enlist(f, Int(armed[k])) }
        for s in 0..<squadCount where squads[s].count > 0 && (Int(f.step) + s) % 10 == 0 { decide(f, s, sides) }
        for k in 0..<armedCount { let i = Int(armed[k]); if RoofView.isUp(c.goal[i]) { hold(f, i); continue }; if minds[i].has(Mind.lame), (f.step &+ UInt64(i)) & 7 == 0 { callForHelp(f, i) }; obey(f, i) }
    }

    /// Joins the nearest squad with room, or starts one.
    private func enlist(_ f: Frame, _ i: Int) {
        let p = f.c.place[i]; var best = -1, near: Float = 5, empty = -1
        for s in 0..<squadCount {
            if squads[s].count == 0 { if empty < 0 { empty = s }; continue }
            guard squads[s].side == minds[i].side, squads[s].count < Self.squadSize else { continue }
            let d = simd_distance(squads[s].anchor, p); if d < near { near = d; best = s }
        }
        if best < 0 {
            if empty >= 0 { best = empty } else if squadCount < Self.maxSquads { best = squadCount; squadCount += 1 } else { return }
            squads[best] = Squad(); squads[best].home = p; squads[best].anchor = p; squads[best].side = minds[i].side; squads[best].front = f.facing(i)
        }
        squads[best].count += 1; squads[best].middle += p; minds[i].squad = UInt16(best); minds[i].post = p
    }

    /// Where is the threat, does the line still face it, and is it time to give ground?
    private func decide(_ f: Frame, _ s: Int, _ sides: Sides) {
        var q = squads[s]; let at = q.middle / Float(q.count)
        if q.bound > 0 { q.bound = q.bound > 10 ? q.bound - 10 : 0; if q.bound == 0, q.half == 0 { q.half = 1; q.bound = 40 } }
        var pull = SIMD2<Float>.zero, near = Float.infinity, close = 0, behind = 0, all = 0
        map.search(at, q.side, rings: 5) { cell, _ in
            let n = min(40, map.foes(cell.y * map.width + cell.x, of: q.side)), to = map.low + (SIMD2(Float(cell.x), Float(cell.y)) + 0.5) * Self.mapCell - at, d = max(1, simd_length(to))
            near = min(near, d); pull += to / d * (Float(n) / (d * d)); all += n
            if d < 7 { close += n }
            if simd_dot(to, q.front) < -0.2 * d, d < 14 { behind += n }
            return true
        }
        q.threat = near; q.flanked = 0
        if all > 0 {
            let l = simd_length(pull)
            if behind > 0, behind * 4 > all { q.flanked = 1 }
            if l > 1e-6 { q.front = simd_normalize(q.front * 0.4 + pull / l * 0.6 + SIMD2(1e-5, 0)) }
            // Give ground when they are nearly on us and too many to stop, or when shot at from the side.
            if q.bound == 0, close > Int(q.count) * 2 || q.flanked == 1, let next = retreat(f, at, q) {
                q.anchor = next; q.bound = 40; q.half = 0; q.moves &+= 1
            }
        }
        if all == 0 || close == 0 && Int(q.seeing) * 4 < Int(q.count), sides.isAwake, case let i = lead(s), sides.group(i, f.c.generation[i]) != nil {
            // Measured soldiers have no post of their own: they go where the horde is, on until some of them see it, or back to camp.
            let p = f.c.place[i], z = f.c.height[i]
            if q.bound == 0, let next = sides.march(f, from: p, z, { isFree(f, p, $0, z) }) {
                let d = next - p, l = simd_length(d); if l > 0.1 { q.front = d / l }
                q.anchor = next; q.home = next; q.bound = 40; q.half = 2
            }
        } else if all == 0, q.bound == 0, simd_distance(q.anchor, q.home) > 1, f.step % 90 < 10 {
            // Quiet again: back towards the place they were given.
            let d = q.home - q.anchor, l = simd_length(d), next = q.anchor + d / l * min(l, 5)
            if isFree(f, q.anchor, next, f.c.height[lead(s)]) { q.anchor = next; q.bound = 40; q.half = 0 }
        }
        squads[s] = q
    }
    private func lead(_ s: Int) -> Int { for k in 0..<armedCount where Int(minds[Int(armed[k])].squad) == s { return Int(armed[k]) }; return 0 }

    /// Sixteen ways to go six units: away from the threat, towards room and friends.
    private func retreat(_ f: Frame, _ at: SIMD2<Float>, _ q: Squad) -> SIMD2<Float>? {
        let z = Float(f.ground.z[f.ground.cellOf(at)]); guard z > -.infinity else { return nil }
        var best: SIMD2<Float>?, worth: Float = 0.2
        for k in 0..<16 {
            let a = Float(k) * .pi / 8, way = SIMD2(cos(a), sin(a)), to = at + way * 6
            var v = -simd_dot(way, q.front)
            let cell = map.cell(to), i = cell.y * map.width + cell.x
            v -= 0.04 * Float(min(30, map.foes(i, of: q.side)))
            v += 0.03 * Float(min(10, q.side == 2 ? map.count[i].z : map.count[i].x))
            if v > worth, isFree(f, at, to, z) { worth = v; best = to }
        }
        return best
    }
    func isFree(_ f: Frame, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ z: Float) -> Bool {
        let n = f.ground.node(f.ground.cellOf(b), z); guard n >= 0, f.ground.clear[n] > 100 else { return false }
        return f.solids.trace(from: [a.x, a.y, z + 0.35], to: [b.x, b.y, Float(f.ground.z[n]) + 0.35]) == nil
    }

    /// One soldier's part: keep a post near the anchor, better one if there is cover, and reload when the others can spare it.
    private func obey(_ f: Frame, _ i: Int) {
        let c = f.c, act = minds[i].act, s = Int(minds[i].squad)
        guard s < squadCount, act == .none || act == .reload, c.flags[i].isDisjoint(with: [.airborne, .stray, .limp]), c.posture[i] != .down, c.posture[i] != .rising else { return }
        let q = squads[s], arm = Arm.of(c.kind[i]), p = c.place[i]
        if act == .none {
            let turn = Int(q.reloading) < max(1, Int(q.count) / 2), low = minds[i].magazine < arm.magazine / 3, quiet = target(f, i) == nil && minds[i].magazine < arm.magazine * 2 / 3
            if turn, minds[i].magazine == 0 || low && Int(q.reloading) < max(1, Int(q.count) / 3) || quiet {
                minds[i].act = .reload; minds[i].clock = UInt8(arm.reload); squads[s].reloading += 1; minds[i].burst = 0
            }
        }
        if (f.step &+ UInt64(i)) % 12 == 0 { settle(f, i, q) }
        // While one half falls back the other keeps firing.
        let waits = q.bound > 0 && q.half != 2 && q.half != UInt8(i & 1)
        let to = minds[i].post - p, l = simd_length(to)
        // An arm's length off is near enough until it is time to move again.
        if l > (c.wish[i] == .zero ? 0.45 : 0.15), !waits, minds[i].act == .none {
            // A bad leg: one long step, one short.
            let lame = minds[i].has(Mind.lame), pace: Float = lame ? (c.stride[i] < 0x8000 ? 0.95 : 0.4) : (q.bound > 0 ? 2 : 1.4)
            order(f, i, to / l * min(pace, l * 4)); minds[i].stoop = 0
            if target(f, i) == nil || q.bound > 0 { c.posture[i] = lame ? .walking : .running; if target(f, i) == nil { f.turn(i, to, 0.3) } }
        } else {
            order(f, i, .zero)
            if c.posture[i] == .running || c.posture[i] == .walking { c.posture[i] = .standing }
            if target(f, i) == nil, q.threat == .infinity { f.turn(i, q.front, 0.1) }
            // Heads down while it whistles, and between bursts.
            minds[i].stoop = minds[i].act == .reload || (minds[i].cover != 0 && (minds[i].suppression > 110 || minds[i].cooldown > 5)) ? 1 : 0
        }
    }

    /// Compare the present post with two others: shielded when crouching, able to fire when standing, not on each other's toes.
    private func settle(_ f: Frame, _ i: Int, _ q: Squad) {
        let c = f.c, z = c.height[i]
        // The foe one can see decides; otherwise wherever the squad expects them.
        var threat = q.front
        if let j = target(f, i) { let d = c.place[j] - c.place[i], l = simd_length(d); if l > 0.1 { threat = d / l } }
        func worth(_ p: SIMD2<Float>) -> (Float, UInt8) {
            let n = f.ground.node(f.ground.cellOf(p), z); guard n >= 0, f.ground.clearance(p, z).d >= Frame.room else { return (-.infinity, 0) }
            let g = Float(f.ground.z[n]), reach = SIMD3(threat.x, threat.y, 0) * 1.3
            var v = -0.22 * simd_distance(p, q.anchor), cover: UInt8 = 0
            if q.threat < .infinity {
                let low = f.solids.trace(from: [p.x, p.y, g + 0.24], to: SIMD3(p.x, p.y, g + 0.24) + reach) != nil || f.movers.hides([p.x, p.y, g + 0.24], SIMD3(p.x, p.y, g + 0.24) + reach)
                let high = f.solids.trace(from: [p.x, p.y, g + Arm.muzzle], to: SIMD3(p.x, p.y, g + Arm.muzzle) + reach * 3) != nil || f.movers.hides([p.x, p.y, g + Arm.muzzle], SIMD3(p.x, p.y, g + Arm.muzzle) + reach)
                if high { v -= 1.5 } else if low { v += 1.5; cover = 1 }
            }
            f.grid.near(p, 0.7) { k in
                if k != i, !c.flags[k].contains(.limp), side(f, k) == minds[i].side { v -= 0.5 * max(0, 1 - simd_distance(p, minds[k].act == .none && Self.isArmed(c.kind[k]) ? minds[k].post : c.place[k]) / 0.7) }
                return true
            }
            return (v, cover)
        }
        var (best, cover) = worth(minds[i].post)
        let r = draw(f, i, 7)
        for k in 0..<2 {
            // One nearby, one anywhere about the anchor.
            let a = Keyed.unit(r << UInt64(k * 12)) * 2 * .pi, far = Keyed.unit(r << UInt64(24 + k * 8)).squareRoot() * (k == 0 ? 1.2 : 3.2)
            let p = (k == 0 ? minds[i].post : q.anchor) + SIMD2(cos(a), sin(a)) * far
            let (v, shield) = worth(p)
            if v > best + 0.15, isFree(f, c.place[i], p, z) { best = v; cover = shield; minds[i].post = p }
        }
        minds[i].cover = cover
    }

    // MARK: Nobody is left behind

    /// Badly hurt with the horde close by: the nearest comrade who is on his feet takes hold and pulls him away from it, behind
    /// something solid if there is anything.
    private func callForHelp(_ f: Frame, _ i: Int) {
        let c = f.c, s = Int(minds[i].squad), p = c.place[i], z = c.height[i]
        guard s < squadCount, c.health[i] < 170, !minds[i].has(Mind.helped), minds[i].act == .none || minds[i].act == .stagger, squads[s].threat < 14,
              c.flags[i].isDisjoint(with: [.airborne, .stray, .limp]) else { return }
        var best = -1, near: Float = 2.5
        f.grid.near(p, 2.5) { k in
            guard k != i, Self.isArmed(c.kind[k]), minds[k].side == minds[i].side, minds[k].generation == c.generation[k], minds[k].act == .none, !minds[k].has(Mind.lame),
                  c.flags[k].isDisjoint(with: [.airborne, .stray, .limp]), c.posture[k] != .down, c.posture[k] != .rising else { return true }
            let d = simd_distance(p, c.place[k]); if d < near { near = d; best = k }
            return true
        }
        guard best >= 0 else { return }
        var to: SIMD2<Float>?, worth: Float = 0
        for k in 0..<12 {
            let a = Float(k) * .pi / 6, way = SIMD2(cos(a), sin(a)); var v = -simd_dot(way, squads[s].front)
            guard v > 0.3 else { continue }
            let q = p + way * 3.4; guard isFree(f, p, q, z) else { continue }
            if f.solids.trace(from: [q.x, q.y, z + 0.24], to: SIMD3(q.x, q.y, z + 0.24) + SIMD3(squads[s].front.x, squads[s].front.y, 0) * 1.6) != nil { v += 1 }
            if v > worth { worth = v; to = q }
        }
        guard let to else { return }
        watch(f, i, best); watch(f, best, i); minds[best].post = to; minds[i].stoop = 0; minds[best].stoop = 0; minds[best].burst = 0
        begin(f, best, .dragging, 150); begin(f, i, .dragged, 0); tally.dragged += 1
    }
    /// One hand has hold of the comrade, the other keeps the horde off: twice a second, whoever is closest to either of them.
    private func fend(_ f: Frame, _ i: Int, _ j: Int) {
        let c = f.c, p = c.place[i], q = c.place[j]; var best = -1, near = Self.elbow
        for at in 0..<2 { let o = at == 0 ? p : q
            f.grid.near(o, Self.elbow) { k in
                guard side(f, k) == 1, c.posture[k] != .dead, c.flags[k].isDisjoint(with: [.limp, .airborne]), abs(c.height[k] - c.height[i]) < 0.6, f.traits[Int(c.kind[k].rawValue)].mass < 100 else { return true }
                let d = simd_distance(o, c.place[k]); if d < near { near = d; best = k }
                return true
            }
        }
        guard best >= 0, isOpen(f, i, best) else { return }
        let away = c.place[best] - (simd_distance(p, c.place[best]) < simd_distance(q, c.place[best]) ? p : q), l = simd_length(away)
        if minds[best].act == .feeding { return }
        letGo(f, best); reel(f, best, 18); c.velocity[best] += (l > 0.01 ? away / l : f.apart(best, i)) * 1.6
    }
    private static let elbow: Float = 0.8, beat: UInt8 = 15
    /// Whether the one who pulls still does.
    func helper(_ f: Frame, _ i: Int) -> Bool { target(f, i).map { minds[$0].act == .dragging && Int(minds[$0].target) == i } ?? false }
    /// On his own again: he stays where he lies and goes on from there.
    func release(_ f: Frame, _ i: Int) {
        minds[i].act = .none; minds[i].target = -1; minds[i].post = f.c.place[i]; order(f, i, .zero)
        if f.c.infection[i] == 0 { f.c.posture[i] = .rising; f.c.timer[i] = 18 } else { begin(f, i, .stagger, 18) }
    }

    /// Backwards, bent over the one he has hold of.
    func drag(_ f: Frame, _ i: Int, _ done: Bool) {
        let c = f.c
        guard let j = target(f, i), minds[j].act == .dragged, Int(minds[j].target) == i else { minds[i].act = .none; minds[i].target = -1; return }
        let p = c.place[i], to = minds[i].post - p, far = simd_length(to), rope = p - c.place[j], l = simd_length(rope)
        // Once is enough for anyone, but a rescue the horde broke off was none: only here does it count.
        if done || far < 0.35 || l > 2.8 { minds[j].marks |= Mind.helped; minds[i].act = .none; minds[i].target = -1; minds[i].post = p; order(f, i, .zero); c.posture[i] = .standing; release(f, j); return }
        if minds[i].clock % Self.beat == Self.beat - 1 { fend(f, i, j) }
        order(f, i, l > 0.7 ? .zero : to / far * 0.75); c.posture[i] = .walking; if l > 0.05 { f.turn(i, -rope, 0.4) }
        order(f, j, l > 0.4 ? rope / l * min(1.1, (l - 0.4) * 5) : .zero); c.posture[j] = .pinned; if l > 0.05 { f.turn(j, rope, 0.3) }
    }
}

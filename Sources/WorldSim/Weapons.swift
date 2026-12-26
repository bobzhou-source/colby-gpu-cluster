import simd
import VoxelEngine

/// How a weapon behaves. Steps and units; damage on the 255 scale of health.
struct Arm {
    var magazine: UInt8 = 0, damage = 0, pause: UInt8 = 0, burst: UInt8 = 0, breath: UInt8 = 0, reload = 0, spread: Float = 0, climb: UInt8 = 0
    static func of(_ k: BodyKind) -> Arm {
        switch k {
        case .rifle: Arm(magazine: 30, damage: 100, pause: 4, burst: 3, breath: 14, reload: 60, spread: 0.009, climb: 34)
        case .heavy: Arm(magazine: 100, damage: 80, pause: 2, burst: 9, breath: 20, reload: 130, spread: 0.014, climb: 16)
        default: Arm()
        }
    }
    static let speed: Float = 105, range: Float = 26, muzzle: Float = 0.47
}

/// A bullet on its way: 40 bytes without gaps.
struct Round {
    var x, y, z, vx, vy, vz: Float
    var owner: Int32, generation: UInt32
    /// Share of its force left, 1 at the muzzle.
    var force: Float
    var life: UInt8, damage: UInt8, side: UInt8, fresh: UInt8
    var at: SIMD3<Float> { [x, y, z] }
    var velocity: SIMD3<Float> { [vx, vy, vz] }
}

/// What one round met in one step. Worked out on any thread, applied in order on one.
struct Strike {
    var end = SIMD3<Float>.zero, normal = SIMD3<Float>.zero, wall = SIMD3<Float>.zero
    var body: Int32 = -1, instance: InstanceID = 0
    var material = Material.matte, struck = false, stopped = false, force: Float = 0
    var near = SIMD4<Int32>(repeating: -1), wet = false
    /// The car it met, if it was one.
    var mover: Int32 = -1
}

/// How much a spot of a wall has taken: 24 bytes. It recovers slowly, so one pair of fists gets nowhere.
struct Strain { var key: UInt64, instance: UInt64, amount: Float, step: UInt32 }

struct Cut { var instance: InstanceID, edit: Edit }

extension Material {
    /// How far a round gets through, in units, before its force is spent. Zero stops it dead.
    var give: Float {
        switch self { case .foliage: 3; case .glass: 0.8; case .matte: 0.35; case .wood: 0.5; case .stone, .metal, .slate, .meadow, .hardscape: 0 }
    }
    /// Damage half a unit of it takes before it gives way. A rifle round does 100.
    var strength: Float {
        switch self { case .glass: 60; case .foliage: 250; case .matte: 600; case .wood: 900; case .slate, .hardscape: 5000; case .stone: 7000; case .metal: 20_000; case .meadow: .infinity }
    }
    /// What it sounds and splinters like.
    var stuff: Stuff {
        switch self { case .foliage, .wood: .wood; case .glass: .glass; case .metal: .metal; case .meadow: .soil; case .matte, .stone, .slate, .hardscape: .stone }
    }
    /// Whether bare hands make any impression.
    var isWeak: Bool { self == .glass || self == .foliage || self == .matte || self == .wood }
}

extension Life {
    // MARK: Aim and fire

    /// Each soldier: look for a foe now and then, face it, and fire when the lane is clear.
    func aim(_ f: Frame, _ w: CrowdWorld) {
        let c = f.c
        for k in 0..<armedCount {
            let i = Int(armed[k])
            if minds[i].cooldown > 0 { minds[i].cooldown -= 1 }
            minds[i].heat -= min(minds[i].heat, 5); if f.step & 1 == 0 { minds[i].suppression -= min(minds[i].suppression, 3) }
            guard c.flags[i].isDisjoint(with: [.airborne, .stray, .limp]), c.posture[i] != .down, c.posture[i] != .rising else { continue }
            // The kick of the last shot dies away.
            if c.posture[i] == .aiming { c.stride[i] -= min(c.stride[i], 0x2A00) }
            let act = minds[i].act
            if act == .reload {
                minds[i].clock -= min(minds[i].clock, 1); c.posture[i] = .seated; minds[i].stoop = 1
                if minds[i].clock == 0 { minds[i].magazine = Arm.of(c.kind[i]).magazine; minds[i].act = .none; minds[i].stoop = 0 }
                continue
            }
            guard act == .none else { continue }
            if (f.step &+ UInt64(i)) & 7 == 0 { seek(f, i) }
            guard let j = target(f, i) else { if menace(f, w, i) { continue }; minds[i].burst = 0; if c.posture[i] == .aiming { c.posture[i] = .standing }; continue }
            let arm = Arm.of(c.kind[i]), to = c.place[j] - c.place[i], far = simd_length(to)
            guard far < Arm.range + 2 else { minds[i].target = -1; continue }
            let moving = c.wish[i] != .zero
            f.turn(i, to, 0.45)
            if !moving { let now: Posture = minds[i].stoop != 0 ? .seated : .aiming; if now == .aiming, c.posture[i] != .aiming { c.stride[i] = 0 }; c.posture[i] = now }
            guard minds[i].cooldown == 0, minds[i].magazine > 0, minds[i].stoop == 0, far > 0.5 else { continue }
            let face = f.facing(i)
            guard simd_dot(face, to) > 0.97 * far else { continue }
            fire(f, w, i, j, arm, to, far, moving)
        }
    }

    /// The nearest foe that can be seen. Neighbours choose differently, or a whole line would shoot at one.
    private func seek(_ f: Frame, _ i: Int) {
        let c = f.c, p = c.place[i], mine = side(f, i), eye = SIMD3(p.x, p.y, c.height[i] + Arm.muzzle)
        let sight = Arm.range * f.sight; var best = -1, worth = sight, tries = 0, first = 99
        map.search(p, mine, rings: Int(sight / Self.mapCell)) { cell, ring in
            if ring > first + 1 || tries >= 4 { return false }
            let a = map.low + SIMD2(Float(cell.x), Float(cell.y)) * Self.mapCell
            var pick = -1, near = worth
            f.grid.near(a + Self.mapCell / 2, Self.mapCell / 2 - 0.01) { j in
                let his = side(f, j)
                guard his != mine, !c.flags[j].contains(.limp) || minds[j].act == .mount || minds[j].act == .climb, his == 1 || Self.isArmed(c.kind[j]) else { return true }
                // Whoever has a comrade in his hands comes first.
                let d = simd_distance(p, c.place[j]) - (minds[j].act == .grabbing ? 3 : 0) + Keyed.unit(Keyed.mix(UInt64(j) << 32 | UInt64(i))) * 2.5
                if d < near { near = d; pick = j }
                return true
            }
            guard pick >= 0 else { return true }
            tries += 1
            if sees(f, eye, pick) { best = pick; worth = near; first = min(first, ring) }
            return true
        }
        if best >= 0 { watch(f, i, best) } else { minds[i].target = -1 }
    }

    /// Whether anything solid stands between a point and a body's chest or head.
    @inline(__always) func sees(_ f: Frame, _ eye: SIMD3<Float>, _ j: Int) -> Bool {
        let q = SIMD3(f.c.place[j].x, f.c.place[j].y, f.c.height[j] + 0.42)
        if f.movers.hides(eye, q) { return false }
        guard let hit = f.solids.trace(from: eye, to: q) else { return true }
        // A shot through leaves or a window still counts as seeing.
        return hit.material.give >= 0.8 && simd_distance(hit.point, q) < 6
    }

    private func fire(_ f: Frame, _ w: CrowdWorld, _ i: Int, _ j: Int, _ arm: Arm, _ to: SIMD2<Float>, _ far: Float, _ moving: Bool) {
        let c = f.c, face = f.facing(i), hand = SIMD2(-face.y, face.x) * -0.05
        let eye = SIMD3(c.place[i].x, c.place[i].y, c.height[i] + Arm.muzzle), tip = c.place[i] + face * 0.28 + hand
        let muzzle = SIMD3(tip.x, tip.y, eye.z)
        if f.solids.trace(from: eye, to: muzzle) != nil || f.movers.hides(eye, muzzle) { minds[i].cooldown = 6; return }
        // Lead the target by the time the round takes, and aim at the chest.
        let lead = c.place[j] + c.velocity[j] * (far / Arm.speed), high = tall(j, c)
        // At the chest; from near by and with a steady hand often at the head, which is all that stops the horde for good.
        let calm = !moving && far > 4 && far < 9 && minds[i].suppression < 60 && draw(f, i, 10) % 100 < Self.headAim
        shoot(f, w, i, arm, from: muzzle, tip, SIMD3(lead.x, lead.y, c.height[j] + high * (high < 0.3 ? 0.6 : high < 0.5 ? 0.72 : calm ? 0.9 : 0.645)) - muzzle, far, moving)
    }

    /// Nobody of the horde in sight, but a kaiju: they fire at its legs.
    private func menace(_ f: Frame, _ w: CrowdWorld, _ i: Int) -> Bool {
        let c = f.c, p = c.place[i]; guard side(f, i) == 0, let leg = w.movers.leg(near: p, within: Arm.range * f.sight) else { return false }
        let eye = SIMD3(p.x, p.y, c.height[i] + Arm.muzzle), to = SIMD2(leg.x, leg.y) - p, far = simd_length(to), moving = c.wish[i] != .zero
        guard far > 3, f.solids.trace(from: eye, to: leg) == nil else { return false }
        // The squad faces it, and takes cover from that side.
        let s = Int(minds[i].squad); if s < squadCount { squads[s].front = to / far }
        f.turn(i, to, 0.45); if !moving { if c.posture[i] != .aiming { c.stride[i] = 0 }; c.posture[i] = .aiming }
        let face = f.facing(i); guard minds[i].cooldown == 0, minds[i].magazine > 0, simd_dot(face, to) > 0.97 * far else { return true }
        let tip = p + face * 0.28 + SIMD2(-face.y, face.x) * -0.05, muzzle = SIMD3(tip.x, tip.y, eye.z)
        if f.solids.trace(from: eye, to: muzzle) != nil || f.movers.hides(eye, muzzle) { minds[i].cooldown = 6; return true }
        shoot(f, w, i, Arm.of(c.kind[i]), from: muzzle, tip, leg - muzzle, far, moving); return true
    }

    private func shoot(_ f: Frame, _ w: CrowdWorld, _ i: Int, _ arm: Arm, from muzzle: SIMD3<Float>, _ tip: SIMD2<Float>, _ aim: SIMD3<Float>, _ far: Float, _ moving: Bool) {
        let c = f.c, face = f.facing(i), reach = simd_length(aim)
        guard reach > 0.05 else { return }
        var spread = arm.spread + Float(minds[i].heat) * (0.045 / 255) + Float(minds[i].suppression) * (0.07 / 255)
        if moving { spread += 0.035 }
        // On a roof the arm is rested on the edge.
        if RoofView.isUp(c.goal[i]) { spread *= 0.5 }
        // Hands shake with something reaching for them.
        spread = spread * Self.nerves + max(0, 5 - far) * Self.shake
        let ahead = aim / reach
        guard laneIsClear(f, i, muzzle, ahead, min(reach + 16, 38), spread) else { minds[i].cooldown = 5; return }
        guard roundCount < Self.maxRounds else { return }
        // Two draws make a bell-shaped spread, tighter up and down than sideways.
        let r = draw(f, i, 2), a = Keyed.unit(r) + Keyed.unit(r << 20) - 1, b = Keyed.unit(Keyed.mix(r)) + Keyed.unit(Keyed.mix(r) << 20) - 1
        let right = simd_normalize(SIMD3(-ahead.y, ahead.x, 0)), up = SIMD3<Float>(0, 0, 1)
        let v = simd_normalize(ahead + right * (a * spread * 2) + up * (b * spread * 1.4)) * Arm.speed
        rounds[roundCount] = Round(x: muzzle.x, y: muzzle.y, z: muzzle.z, vx: v.x, vy: v.y, vz: v.z, owner: Int32(i), generation: c.generation[i],
                                   force: 1, life: 14, damage: UInt8(arm.damage), side: side(f, i), fresh: 1)
        roundCount += 1; tally.shots += 1
        minds[i].magazine -= 1; minds[i].heat = UInt8(min(255, Int(minds[i].heat) + Int(arm.climb)))
        minds[i].burst += 1
        if minds[i].burst >= arm.burst { minds[i].burst = 0; minds[i].cooldown = arm.breath + UInt8(r >> 40 & 7) } else { minds[i].cooldown = arm.pause }
        if !moving { c.stride[i] = 0xFF00 }
        let throwOut = 0.7 + 0.5 * Keyed.unit(r << 10)
        remark(w, .casing(at: SIMD3(tip.x - face.x * 0.16, tip.y - face.y * 0.16, muzzle.z), velocity: SIMD3(face.y * throwOut, -face.x * throwOut, 1.1)), 90)
        w.alarm(at: tip, fear: 2.5, noise: 1.2)
    }

    /// No friend, nobody unarmed, inside the cone the round may take, and a little beyond the target.
    private func laneIsClear(_ f: Frame, _ i: Int, _ from: SIMD3<Float>, _ ahead: SIMD3<Float>, _ reach: Float, _ spread: Float) -> Bool {
        let c = f.c, mine = side(f, i), a = SIMD2(from.x, from.y), flat = SIMD2(ahead.x, ahead.y), l = simd_length(flat)
        guard l > 1e-3 else { return false }
        let way = flat / l; var clear = true
        // Wide lanes far out would visit many bins: the near part, where friends stand, is checked to its full width.
        f.along(a, a + way * reach, 0.35) { k in
            guard clear, k != i, c.posture[k] != .dead, side(f, k) == mine else { return }
            let d = c.place[k] - a, t = simd_dot(d, way)
            // Someone at one's elbow is already beside the muzzle.
            guard t > -0.3, t < reach else { return }
            let off = abs(d.x * way.y - d.y * way.x)
            if off < 0.2 + 2 * spread * max(0, t), c.height[k] + tall(k, c) > from.z + ahead.z * t - 0.12 - spread * t { clear = false }
        }
        return clear
    }

    /// Height of the part of a body a round can hit.
    @inline(__always) func tall(_ i: Int, _ c: Columns) -> Float {
        if minds[i].stoop != 0 { return 0.36 }
        switch c.posture[i] { case .down, .crawling, .pinned, .dead: return 0.2; case .feeding: return 0.42; default: return 0.62 }
    }
    /// How the fight is balanced: with these about 60 of a hundred of the horde still stand 20 s after the first shot, and the
    /// line gives way here and there (crowd-trial odds). How much wider than on the range the living shoot, and wider still per
    /// unit nearer than five; of a hundred shots from near by, how many are meant for the head; the share of a round's damage
    /// a dead trunk feels; how many steps it reels; of a hundred heavy hits, how many take the leg or the arm off.
    static let nerves: Float = 2.5, shake: Float = 0.03, headAim: UInt64 = 15, trunk: Float = 0.34, reel = 3, legsOff: UInt64 = 15, armsOff: UInt64 = 40

    /// What a round that comes to `p` along `way` strikes; nil is the trunk.
    func part(_ f: Frame, _ j: Int, at p: SIMD3<Float>, _ way: SIMD2<Float>) -> Part? {
        let c = f.c, high = tall(j, c), z = (p.z - c.height[j]) / high
        // Of somebody on the ground there is not much to choose from.
        if high < 0.3 { return draw(f, j, 11) % 100 < 35 ? .head : nil }
        if z > 0.81 { return .head }
        let face = f.facing(j), q = SIMD2(p.x, p.y) - c.place[j], aside = q - way * simd_dot(q, way), left = simd_dot(aside, SIMD2(-face.y, face.x))
        if z < 0.38 { return left > 0 ? .leftLeg : .rightLeg }
        return abs(left) > 0.085 ? (left > 0 ? .leftArm : .rightArm) : nil
    }

    /// A round in the flesh. The horde feels little: only the head stops it at once, but arms and legs come off.
    func pierce(_ f: Frame, _ w: CrowdWorld, _ j: Int, _ damage: Float, at p: SIMD3<Float>, _ v: SIMD3<Float>) {
        let way = simd_normalize(SIMD2(v.x, v.y) + SIMD2(1e-6, 0)), part = part(f, j, at: p, way), dead = side(f, j) == 1; var share: Float
        switch part {
        case nil, .waist: share = dead ? Self.trunk : 1
        case .head: share = damage < 30 ? 1 : (dead || !Self.isArmed(f.c.kind[j]) ? 4 : 1.6); tally.heads += 1       // Helmets help a little.
        case .leftArm, .rightArm: share = dead ? 0.4 : 0.5
        case .leftLeg, .rightLeg: share = dead ? 0.4 : 0.6
        }
        let along = simd_normalize(v), loose = dead && damage > 50 && draw(f, j, 12) % 100 < (part == .leftLeg || part == .rightLeg ? Self.legsOff : Self.armsOff)
        hurt(f, w, j, Int(damage * share), push: way * (0.011 * damage), .bullet, at: p, along: along, part: part)
        guard loose, f.c.posture[j] != .dead, let part, part != .head else { return }
        sever(f, w, j, part, along * 1.6 + SIMD3(0, 0, 0.7))
        // Who rides a car or hangs in a window is held by it, and reels when it lets go.
        if minds[j].act != .mount, minds[j].act != .hauled { letGo(f, j); reel(f, j, 14) }
    }

    /// For what is only looked at: dropped early in a busy step, so that what matters still finds room.
    @inline(__always) func remark(_ w: CrowdWorld, _ e: SimEvent, _ room: Int) { if w.events.count < room { w.note(e) } }

    // MARK: Rounds

    func fly(_ f: Frame, _ w: CrowdWorld) {
        let n = roundCount, chunk = 48
        w.workers.run((n + chunk - 1) / chunk) { part in for k in part * chunk..<min(n, (part + 1) * chunk) { strikes[k] = trace(f, rounds[k]) } }
        var kept = 0
        for k in 0..<n {
            var r = rounds[k]; let s = strikes[k]
            if r.fresh != 0 { w.note(.shot(from: r.at, to: s.end, hit: s.body >= 0)); r.fresh = 0 }
            for m in 0..<4 where s.near[m] >= 0 { rattle(f, Int(s.near[m]), r) }
            if s.wet { remark(w, .impact(at: s.wall, normal: [0, 0, 1], along: simd_normalize(r.velocity), stuff: .water), 110) }
            if s.struck { remark(w, .impact(at: s.wall, normal: s.normal, along: simd_normalize(r.velocity), stuff: s.material.stuff), 110)
                if s.mover >= 0 { w.movers.hit(Int(s.mover), s.wall, Float(r.damage) * r.force, isGlass: s.material == .glass) }
                else { wear(f, at: s.wall, inward: -s.normal, s.material, s.instance, Float(r.damage) * r.force, hole: 0.24) } }
            if s.body >= 0 {
                let j = Int(s.body); tally.hits += 1
                let o = Int(r.owner)
                if o >= 0, o < f.rows, f.c.generation[o] == r.generation, RoofView.isUp(f.c.goal[o]) { tally.above += 1 }
                if side(f, j) == r.side { tally.friendly += 1 }
                pierce(f, w, j, Float(r.damage) * s.force, at: s.end, r.velocity)
                continue
            }
            if s.stopped { continue }
            r.x = s.end.x; r.y = s.end.y; r.z = s.end.z; r.force = s.force; r.life -= 1
            if r.life > 0, r.z > -8 { rounds[kept] = r; kept += 1 }
        }
        roundCount = kept
    }

    /// One round's next step through the bricks and the crowd. Reads only.
    private func trace(_ f: Frame, _ r: Round) -> Strike {
        let c = f.c, a = r.at, b = a + r.velocity * Frame.dt
        var s = Strike(); s.end = b; s.force = r.force
        // Well away from every wall there is only the ground to meet.
        let from = SIMD2(a.x, a.y), cell = f.ground.cellOf(from), floor = Float(f.ground.z[cell])
        let open = f.ground.clear[cell] > 960 && abs(floor - c.height[Int(r.owner)]) < 0.01 && max(a.z, b.z) < floor + 0.8 && min(a.z, b.z) > floor + 0.05
        if !open, let hit = f.solids.trace(from: a, to: b) {
            s.struck = true; s.wall = hit.point; s.normal = hit.normal; s.material = hit.material; s.instance = hit.instance
            (s.end, s.force) = through(f, hit.point, simd_normalize(r.velocity), hit.material, r.force, limit: b)
            s.stopped = s.force <= 0
        }
        if !open, s.end.z < 1, let level = f.solids.water(at: [s.end.x, s.end.y]), a.z > level, s.end.z <= level {
            s.end = a + (s.end - a) * ((a.z - level) / (a.z - s.end.z)); s.wall = s.end; s.struck = false; s.stopped = true; s.wet = true
        }
        // A car stops it with its doors and lets it through its windows with half its force.
        if let m = f.movers.trace(a, s.end) { let p = a + (s.end - a) * m.t
            s.struck = true; s.wall = p; s.normal = m.normal; s.material = m.isGlass ? .glass : .metal; s.instance = .max; s.mover = Int32(m.body); s.wet = false
            if m.isGlass { s.force = min(s.force, r.force * 0.5); s.stopped = s.force < 0.1 } else { s.end = p; s.force = 0; s.stopped = true } }
        // Someone may stand before the wall; whoever stands behind a wall it went through is met with what force is left.
        let end = SIMD2(s.end.x, s.end.y), d = end - from, l = simd_length(d)
        guard l > 1e-4 else { return s }
        let way = d / l, wall = s.struck ? simd_dot(SIMD2(s.wall.x, s.wall.y) - from, way) : .infinity
        var first = l, near = 0
        f.along(from, end, 0.55) { j in
            guard j != Int(r.owner) || c.generation[j] != r.generation, c.posture[j] != .dead else { return }
            let q = c.place[j] - from, t = simd_dot(q, way), off = abs(q.x * way.y - q.y * way.x), radius = min(0.3, f.traits[Int(c.kind[j].rawValue)].radius)
            guard t > -radius, t < l + radius, off < 0.55 else { return }
            let z = a.z + (s.end.z - a.z) * max(0, min(1, t / l)), foot = c.height[j]
            guard z > foot - 0.4, z < foot + tall(j, c) + 0.4 else { return }
            if off < radius, z > foot, z < foot + tall(j, c) {
                let enter = max(0, t - (radius * radius - off * off).squareRoot())
                if enter < first || (enter == first && Int32(j) < s.body) { first = enter; s.body = Int32(j) }
            } else if near < 4 { s.near[near] = Int32(j); near += 1 }
        }
        if s.body >= 0 {
            if first < wall { s.struck = false; s.force = r.force; s.stopped = false }; s.wet = false
            s.end = a + (s.end - a) * (first / l)
        }
        return s
    }

    /// Follows a round into a solid. Returns where it comes out and what force is left; zero means it stays there.
    private func through(_ f: Frame, _ at: SIMD3<Float>, _ way: SIMD3<Float>, _ m: Material, _ force: Float, limit: SIMD3<Float>) -> (SIMD3<Float>, Float) {
        guard m.give > 0 else { return (at, 0) }
        let depth = m.give * force, step: Float = 0.05
        var t: Float = step
        while t < depth {
            let p = at + way * t
            if !f.solids.isSolid(p) {
                // Out again. It goes no further than it would have in free air.
                return (simd_dot(limit - p, way) > 0 ? endOfFlight(f, p, limit, way) : p, force - t / m.give * force)
            }
            t += step
        }
        return (at, 0)
    }
    /// Behind the first wall there may be a second: stop short of it and let the next step meet it.
    private func endOfFlight(_ f: Frame, _ p: SIMD3<Float>, _ limit: SIMD3<Float>, _ way: SIMD3<Float>) -> SIMD3<Float> {
        guard let hit = f.solids.trace(from: p, to: limit) else { return limit }
        return hit.point - way * min(0.01, simd_distance(hit.point, p))
    }

    /// A round went by close enough to hear.
    private func rattle(_ f: Frame, _ j: Int, _ r: Round) {
        guard side(f, j) != 1 || minds[j].act == .feeding else { return }
        // One's own side firing past an ear is unpleasant; being shot at is another matter.
        let much = side(f, j) == r.side ? 4 : 70
        if Self.isArmed(f.c.kind[j]) || minds[j].act == .feeding { minds[j].suppression = UInt8(min(255, Int(minds[j].suppression) + much)) }
        else { f.c.fear[j] = UInt8(min(255, Int(f.c.fear[j]) + much)) }
    }

    // MARK: Walls wear out

    /// Adds damage to one half-unit spot of a wall and cuts a hole when it has had enough.
    /// `hole` is the radius of a chip; for hands, `door` asks for an opening a body fits through.
    @discardableResult
    func wear(_ f: Frame, at p: SIMD3<Float>, inward: SIMD3<Float>, _ m: Material, _ instance: InstanceID, _ amount: Float, hole: Float, door: Float? = nil) -> Bool {
        guard m.strength < .infinity, instance != .max else { return false }
        let q = simd_int((p + inward * 0.02) * 2) &+ 4096
        let key = (UInt64(UInt32(bitPattern: q.x)) & 0x3FFF | (UInt64(UInt32(bitPattern: q.y)) & 0x3FFF) << 14 | (UInt64(UInt32(bitPattern: q.z)) & 0x3FFF) << 28) | 1 << 63 | (door != nil ? 1 << 62 : 0)
        let home = Int(Keyed.mix(key ^ instance) & UInt64(Self.strains - 1))
        var slot = -1, weakest = Float.infinity
        for t in 0..<8 {
            let k = (home + t) & (Self.strains - 1)
            if strain[k].key == key, strain[k].instance == instance { slot = k; break }
            let left = strain[k].key == 0 ? -1 : strain[k].amount - Float(UInt32(truncatingIfNeeded: f.step) &- strain[k].step) * Self.mend
            if left < weakest { weakest = left; slot = k }
        }
        let now = UInt32(truncatingIfNeeded: f.step)
        if strain[slot].key != key || strain[slot].instance != instance { strain[slot] = Strain(key: key, instance: instance, amount: 0, step: now) }
        let had = max(0, strain[slot].amount - Float(now &- strain[slot].step) * Self.mend) + amount
        strain[slot].amount = had; strain[slot].step = now
        guard had >= m.strength * (door != nil ? 2 : 1), cutCount < Self.maxCuts else { return false }
        strain[slot] = Strain(key: 0, instance: 0, amount: 0, step: 0)
        if let floor = door {
            // As wide as a shoulder and a half to each side, as deep as a thin wall.
            let c = p + inward * 0.3, half = SIMD3<Float>(0.62, 0.62, 0)
            cut(instance, .box(low: [c.x - half.x, c.y - half.y, floor + 0.04], high: [c.x + half.x, c.y + half.y, floor + 1.1], char: false))
        } else { cut(instance, .sphere(center: p + inward * hole * 0.4, radius: hole, char: false)) }
        return true
    }
    /// What a wall recovers in one step, in rounds' damage: 40 a second.
    static let mend: Float = 40.0 / 30

    func cut(_ instance: InstanceID, _ edit: Edit) { guard cutCount < Self.maxCuts else { return }; (cuts + cutCount).initialize(to: Cut(instance: instance, edit: edit)); cutCount += 1 }
}

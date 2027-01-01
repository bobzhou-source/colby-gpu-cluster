import simd
import VoxelEngine

/// A body thrown hard enough to lose its footing: eight points held together by links. Points, and where they were a step ago.
struct Doll {
    static let points = 8, links = 13
    var row: Int32 = -1, generation: UInt32 = 0, age: UInt16 = 0, still: UInt16 = 0
}

extension Life {
    /// Head, chest, belly, hip, hands, feet: sideways, forward, up.
    static let shape: [SIMD3<Float>] = [[0, 0, 0.58], [0, 0, 0.43], [0, 0, 0.33], [0, 0, 0.23], [0.13, 0, 0.27], [-0.13, 0, 0.27], [0.07, 0, 0.04], [-0.07, 0, 0.04]]
    static let bones: [(Int, Int)] = [(0, 1), (1, 2), (2, 3), (1, 4), (1, 5), (3, 6), (3, 7), (0, 2), (1, 3), (4, 5), (6, 7), (2, 6), (2, 7)]
    static let maxDolls = 96, skin: Float = 0.03
    /// Speed at which a body goes limp instead of merely being knocked over.
    static let limpSpeed: Float = 1.5

    /// Off the ground with a velocity. Whether a doll carries it is settled at the end of the step.
    func launch(_ f: Frame, _ i: Int, _ velocity: SIMD2<Float>, _ lift: Float) {
        let c = f.c, share = 1 / f.traits[Int(c.kind[i].rawValue)].mass
        guard c.posture[i] != .dead, !c.flags[i].contains(.limp) else { return }
        letGo(f, i); c.velocity[i] = velocity * share; c.lift[i] = lift * share
        c.flags[i].remove([.lingering, .fighting, .stray]); c.flags[i].insert(.airborne); c.posture[i] = .down
    }

    /// Hands the bodies that fly fastest to the free dolls; equal speeds go by row. The rest fly as one point, which ends the same way.
    func adopt(_ f: Frame) {
        let c = f.c
        while dollCount < Self.maxDolls {
            var best = -1, worth = Self.limpSpeed
            for k in 0..<flyerCount {
                let i = Int(flyers[k]); guard minds[i].doll == Store.none else { continue }
                let s = simd_length(c.velocity[i]) + abs(c.lift[i]); if s > worth { worth = s; best = i }
            }
            guard best >= 0 else { break }
            let i = best, p = SIMD3(c.place[i].x, c.place[i].y, c.height[i]), face = f.facing(i), right = SIMD3(face.y, -face.x, 0), d = dollCount
            let v = SIMD3(c.velocity[i].x, c.velocity[i].y, c.lift[i]) * Frame.dt, r = draw(f, i, 8)
            // A shoulder's width is free of walls about any walker, so every point starts in the open. The blow lands high: the head goes first.
            let low = minds[i].act == .dead ? f.solids.support([p.x, p.y, p.z + 0.3]).z : p.z
            for k in 0..<Doll.points {
                let s = Self.shape[k]; var q = SIMD3(p.x, p.y, max(p.z, low)) + right * s.x; q.z += s.z
                if f.solids.isSolid(q) { q = SIMD3(p.x, p.y, p.z + 0.3) }
                let spin = (s.z - 0.3) * 1.2 + (Keyed.unit(r << UInt64(k * 5)) - 0.5) * 0.35
                joints[d * Doll.points + k] = q; joints[(Self.maxDolls + d) * Doll.points + k] = q - v * (1 + spin)
            }
            dolls[d] = Doll(row: Int32(i), generation: c.generation[i]); dollCount += 1
            minds[i].doll = UInt16(d); if minds[i].act != .dead { minds[i].act = .limp }
            c.flags[i].remove([.airborne, .fighting]); c.flags[i].insert([.limp, .ordered]); c.velocity[i] = .zero; c.lift[i] = 0; c.wish[i] = .zero
        }
        // The dead that no doll took simply lie down.
        for k in 0..<flyerCount { let i = Int(flyers[k]); if minds[i].act == .dead, minds[i].doll == Store.none { c.velocity[i] = .zero; c.lift[i] = 0 } }
    }

    /// Everyone in the air without a doll, and the dead who were hit hard enough to be thrown.
    func gather(_ f: Frame) {
        let c = f.c; flyerCount = 0
        for i in 0..<f.rows where c.flags[i].contains(.airborne) && minds[i].doll == Store.none && minds[i].generation == c.generation[i] && c.posture[i] == .down { flyers[flyerCount] = Int32(i); flyerCount += 1 }
        // A corpse can be launched repeatedly between steps. Its row only needs
        // one slot, and the living flyers have already taken some of the buffer.
        if freshCount <= capacity - flyerCount {
            for k in 0..<freshCount { let i = Int(fresh[k]); if minds[i].act == .dead, c.flags[i].contains(.alive), minds[i].doll == Store.none { flyers[flyerCount] = Int32(i); flyerCount += 1 } }
        } else {
            var queued = Set(UnsafeBufferPointer(start: flyers, count: flyerCount))
            for k in 0..<freshCount { let i = Int(fresh[k]); if minds[i].act == .dead, c.flags[i].contains(.alive), minds[i].doll == Store.none, queued.insert(fresh[k]).inserted { flyers[flyerCount] = fresh[k]; flyerCount += 1 } }
        }
        freshCount = 0
    }

    @inline(__always) static func heading(_ v: SIMD2<Float>) -> UInt16 { UInt16(truncatingIfNeeded: Int(atan2(v.y, v.x) * (32768 / .pi))) }

    /// How a body that has just died comes to lie. The blow decides whether it falls on its back, front or side, which way the head points and whether
    /// it is flung out or crumples; the rest comes from the body's own number. `yaw` is from hip to head, the high byte of `stride` a `CorpsePose`.
    func lieDown(_ f: Frame, _ i: Int, _ push: SIMD2<Float>) {
        let c = f.c, r = draw(f, i, 60), force = simd_length(push), face = f.facing(i), pick = Keyed.unit(r), stray = Keyed.unit(r << 21) - 0.5, side = r & 1 == 0 ? 2 : 3
        var how: Int, way: SIMD2<Float>, loose: Float
        if force > 0.25 { let along = simd_dot(push, face) / force
            // Knocked over backwards, thrown on the face from behind, spun round by a blow from the side. The head goes where the blow went.
            how = along > 0.35 ? (pick < 0.75 ? 1 : side) : along < -0.35 ? (pick < 0.75 ? 0 : side) : pick < 0.5 ? side : pick < 0.75 ? 0 : 1
            way = push / force; loose = 1.4
        } else { how = pick < 0.3 ? 0 : pick < 0.6 ? 1 : side; way = how == 0 ? -face : face; loose = 2.6 }
        let a = stray * loose, turned = SIMD2(way.x * cos(a) - way.y * sin(a), way.x * sin(a) + way.y * cos(a))
        c.yaw[i] = Self.heading(turned); c.stride[i] = UInt16(how << 6 | (force > 0.9 ? 32 : 0) | Int(r >> 1 & 31)) << 8
        unlike(f, i)
    }

    /// No two that lie close together lie alike: whoever comes later takes the next pose of the same sort.
    private func unlike(_ f: Frame, _ i: Int) {
        let c = f.c; var used: UInt32 = 0; let mine = c.stride[i] >> 8, sort = mine >> 5
        f.grid.near(c.place[i], 1.8) { j in if j != i, c.posture[j] == .dead, c.flags[j].contains(.alive), c.stride[j] >> 13 == sort { used |= 1 << UInt32(c.stride[j] >> 8 & 31) }; return true }
        var n = UInt32(mine & 31); guard used >> n & 1 == 1, used != .max else { return }
        repeat { n = (n + 1) & 31 } while used >> n & 1 == 1
        c.stride[i] = (sort << 5 | UInt16(n)) << 8
    }

    func tumble(_ f: Frame, _ w: CrowdWorld) {
        gather(f)
        if flyerCount > 0 { adopt(f) }
        guard dollCount > 0 else { return }
        w.workers.run((dollCount + 7) / 8) { part in for d in part * 8..<min(dollCount, part * 8 + 8) { swing(f, d) } }
        var d = 0
        while d < dollCount {
            let i = Int(dolls[d].row)
            guard f.c.flags[i].contains(.alive), f.c.generation[i] == dolls[d].generation, minds[i].doll == UInt16(d) else { drop(d); continue }
            let hip = joints[d * Doll.points + 3]
            f.c.place[i] = SIMD2(hip.x, hip.y); f.c.height[i] = hip.z - 0.1
            if f.solids.isSolid([hip.x, hip.y, hip.z + 0.2]) { f.c.height[i] = hip.z - 0.3 }
            // The dead lie the way they tumble; at rest nothing turns them any more.
            if minds[i].act == .dead { let lean = joints[d * Doll.points] - hip; if lean.x * lean.x + lean.y * lean.y > 0.02 { f.c.yaw[i] = Self.heading(SIMD2(lean.x, lean.y)) } }
            if dolls[d].still >= 12 || dolls[d].age > 240 { lay(f, i, hip); drop(d); continue }
            d += 1
        }
    }

    /// How fast the doll of row `i` is going, or nil where none carries it.
    func tumble(_ i: Int, _ c: Columns) -> SIMD3<Float>? {
        let d = Int(minds[i].doll); guard minds[i].doll != Store.none, d < dollCount, dolls[d].row == Int32(i), dolls[d].generation == c.generation[i] else { return nil }
        return (joints[d * Doll.points + 3] - joints[(Self.maxDolls + d) * Doll.points + 3]) / Frame.dt
    }

    /// One step of a doll: fall, keep its links, and never end up on the far side of anything solid. Writes only its own points.
    private func swing(_ f: Frame, _ d: Int) {
        let p = joints + d * Doll.points, was = joints + (Self.maxDolls + d) * Doll.points, fall = Frame.gravity * Frame.dt * Frame.dt
        var held: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
        held = (p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7])
        let edge = f.ground.low + 0.6, far = f.ground.low + SIMD2(Float(f.ground.width), Float(f.ground.depth)) * Footing.cell - 0.6
        for k in 0..<Doll.points { p[k] += (p[k] - was[k]) * 0.995; p[k].z -= fall }
        for _ in 0..<3 { for (a, b) in Self.bones {
            let to = p[b] - p[a], l = max(1e-4, simd_length(to)), want = simd_distance(Self.shape[a], Self.shape[b]), off = to * ((l - want) / l * 0.5)
            p[a] += off; p[b] -= off
        } }
        var most: Float = 0
        withUnsafePointer(to: &held) { raw in raw.withMemoryRebound(to: SIMD3<Float>.self, capacity: Doll.points) { old in
            for k in 0..<Doll.points {
                let a = old[k]; var b = p[k]
                b.x = min(far.x, max(edge.x, b.x)); b.y = min(far.y, max(edge.y, b.y))
                let l = simd_distance(a, b); was[k] = a
                if l > 1e-5, let hit = f.solids.trace(from: a, to: b + (b - a) * (Self.skin / l)) {
                    // Slide along the surface, slowed by it.
                    var q = hit.point + hit.normal * Self.skin
                    if f.solids.isSolid(q) || f.solids.trace(from: a, to: q) != nil { q = a }
                    let v = b - a, into = simd_dot(v, hit.normal), along = v - hit.normal * into
                    b = q; was[k] = q - along * 0.55 + hit.normal * (into * 0.25)
                }
                p[k] = b; most = max(most, simd_distance(a, b))
            }
        } }
        dolls[d].age += 1; dolls[d].still = most < 0.012 ? dolls[d].still + 1 : 0
    }

    /// It has come to rest: back on its own legs in a while, or not at all.
    private func lay(_ f: Frame, _ i: Int, _ hip: SIMD3<Float>) {
        let c = f.c
        c.height[i] = f.solids.support(hip).z; minds[i].doll = Store.none; c.gait[i].level()
        guard minds[i].act != .dead else {
            defer { unlike(f, i)
                // On top of whoever lies there already.
                let base = c.height[i]; c.height[i] = base + 0.6; let z = f.rest(i, base: base); c.height[i] = base + z; if z > 0 { c.gait[i].raise = z; c.gait[i].aimZ = z; c.gait[i].top = c.height[i] } }
            // Not half inside a wall, where there is ground to lie on.
            var p = c.place[i]
            for _ in 0..<6 { let (d, away) = f.ground.clearance(p, c.height[i]); if d >= Frame.room { break }; p += away * (Frame.room + 0.02 - d) }
            @inline(__always) func free(_ p: SIMD2<Float>) -> Bool { f.ground.node(f.ground.cellOf(p), c.height[i]) >= 0 && f.ground.clearance(p, c.height[i]).d >= Frame.bare }
            if free(p) { c.place[i] = p; return }
            // In a nook or under something low: the nearest free ground it can be reached from.
            for k in 0..<32 {
                let a = Float(k & 7) * .pi / 4, q = c.place[i] + SIMD2(cos(a), sin(a)) * (0.3 * Float(1 + k / 8))
                if free(q), f.solids.trace(from: hip, to: [q.x, q.y, hip.z]) == nil { c.place[i] = q; return }
            }
            return
        }
        if f.isOwn(i) { minds[i].act = .none; c.flags[i].remove(.limp); c.posture[i] = .down; c.timer[i] = UInt16(20 + draw(f, i, 9) % 40); return }
        minds[i].act = .none; c.flags[i].remove(.limp); if !Self.isArmed(c.kind[i]) { c.flags[i].remove(.ordered) }
        c.posture[i] = .down; c.timer[i] = UInt16(30 + draw(f, i, 9) % 60)
        f.settle(i)
    }

    /// Time has passed unseen: whatever was in the air has landed.
    func wake(_ f: Frame) {
        roundCount = 0
        while dollCount > 0 { lay(f, Int(dolls[0].row), joints[3]); drop(0) }
    }

    /// The last doll takes the place of one that is done.
    func drop(_ d: Int) {
        let i = Int(dolls[d].row); if minds[i].doll == UInt16(d) { minds[i].doll = Store.none }
        dollCount -= 1; guard d != dollCount else { return }
        dolls[d] = dolls[dollCount]
        for k in 0..<Doll.points { joints[d * Doll.points + k] = joints[dollCount * Doll.points + k]; joints[(Self.maxDolls + d) * Doll.points + k] = joints[(Self.maxDolls + dollCount) * Doll.points + k] }
        let moved = Int(dolls[d].row)
        if minds[moved].generation == dolls[d].generation { minds[moved].doll = UInt16(d) }
    }

    /// Limbs of the dolls in the camera's window, for the picture only.
    func details(_ store: Store, in window: (low: SIMD2<Float>, high: SIMD2<Float>)?) -> [BodyDetail] {
        (0..<dollCount).compactMap { d in
            let i = Int(dolls[d].row), p = store.columns.place[i]
            if let w = window, !(all(p .>= w.low) && all(p .<= w.high)) { return nil }
            return BodyDetail(id: store.id(i), points: (0..<Doll.points).map { joints[d * Doll.points + $0] })
        }
    }
}

/// A part that came off, by its row in the body table: what it is and how it flies stands there.
struct Limb { var row: Int32 = 0, generation: UInt32 = 0, rest: UInt32 = 0, held = false }

extension Life {
    static let maxLimbs = 192, limbRest: UInt32 = 600

    /// Takes a part off a body and throws it. What is off already stays off.
    func sever(_ f: Frame, _ w: CrowdWorld, _ i: Int, _ part: Part, _ velocity: SIMD3<Float>) {
        let c = f.c, above = Part.head.mark | Mind.arms
        guard !minds[i].has(part.mark), !(minds[i].has(Part.waist.mark) && part.mark & above != 0) else { return }
        let had = minds[i].marks; minds[i].marks |= part.mark; minds[i].bleed(5); tally.severed += 1
        let face = f.facing(i), left = SIMD2(-face.y, face.x), lies = had & Mind.legs != 0 || tall(i, c) < 0.3 && c.posture[i] != .dead
        let (aside, up): (Float, Float) = switch part { case .head: (0, 0.56); case .leftArm: (0.13, 0.4); case .rightArm: (-0.13, 0.4); case .leftLeg: (0.06, 0.16); case .rightLeg: (-0.06, 0.16); case .waist: (0, 0.4) }
        let size = f.isOwn(i) && w.folk.isKnown(i, c) ? w.folk.errants[i].tuning.size : 1
        let q = c.place[i] + left * (aside * size); var at = SIMD3(q.x, q.y, c.height[i] + (lies ? 0.1 : up) * size)
        // An arm can reach where nobody could stand.
        if f.solids.isSolid(at) || f.solids.isSolid(at + SIMD3(0, 0, 0.04)) { at = SIMD3(c.place[i].x, c.place[i].y, c.height[i] + 0.1) }
        remark(w, .severed(f.id(i), part: part, at: at, velocity: velocity), 180)
        if limbCount == Self.maxLimbs {
            guard var old = (0..<limbCount).first(where: { !limbs[$0].held }) else { return }
            for k in (old + 1)..<limbCount where !limbs[k].held && limbs[k].rest > limbs[old].rest { old = k }
            bury(w, old)
        }
        guard let id = w.store.spawn(.limb, at: SIMD2(at.x, at.y), height: at.z) else { return }
        let r = Int(id.index)
        c.flags[r].insert([.limp, .ordered]); c.posture[r] = .dead; c.look[r] = c.look[i]; c.yaw[r] = c.yaw[i]
        if f.isOwn(i), w.folk.isKnown(i, c) { w.folk.fresh(r, c).pointee.tuning = w.folk.errants[i].tuning }
        // The God Box's kinds need a whole byte: theirs goes to where a limb has no use for a sickness.
        if c.kind[i].rawValue >= 16 { c.health[r] = part.rawValue; c.infection[r] = c.kind[i].rawValue } else { c.health[r] = part.rawValue | c.kind[i].rawValue << 4 }
        c.velocity[r] = SIMD2(velocity.x, velocity.y); c.lift[r] = velocity.z
        // The upper half goes without what it had lost before.
        minds[r] = Mind(); minds[r].generation = id.generation; minds[r].marks = part == .waist ? had & above : 0; minds[r].bleed(12)
        limbs[limbCount] = Limb(row: Int32(r), generation: id.generation); limbCount += 1
    }

    /// What a blow that killed does to the body.
    func tear(_ f: Frame, _ w: CrowdWorld, _ i: Int, _ cause: Wound, _ part: Part?, _ along: SIMD3<Float>, _ force: Float) {
        let r = draw(f, i, 14); minds[i].bleed(4)
        @inline(__always) func luck(_ k: UInt64, _ percent: UInt64) -> Bool { (r >> (k * 8) & 255) * 100 < percent * 256 }
        @inline(__always) func off(_ p: Part, _ k: UInt64, _ much: Float) {
            let a = Keyed.unit(r << (k * 7)) * 2 * .pi
            sever(f, w, i, p, along * much + SIMD3(cos(a) * 0.9, sin(a) * 0.9, 1 + Keyed.unit(r << (k * 5 + 3)) * 1.2))
        }
        switch cause {
        case .bullet: if part == .head, luck(0, 40) { off(.head, 0, 1.2) } else if let part, part != .waist, force > 0.6, luck(1, 35) { off(part, 1, 1.4) }
        case .bite: if luck(0, 40) { off(luck(1, 50) ? .leftArm : .rightArm, 0, 0.5) }
        case .claw, .burn, .frost, .etch, .shock, .sickness, .drowning, .hunger, .age, .drained, .curse, .hand: break
        case .blast, .crush:
            // Rifle butts only knock down.
            guard force > 0.6 else { return }
            let much = min(2.5, force)
            if luck(0, 35) { off(.waist, 0, much) } else { if luck(1, 40) { off(.head, 1, much) }; if luck(2, 50) { off(.leftArm, 2, much) }; if luck(3, 50) { off(.rightArm, 3, much) } }
            if luck(4, 45) { off(.leftLeg, 4, much) }; if luck(5, 45) { off(.rightLeg, 5, much) }
        }
    }

    /// A push that wounds as well: near the middle it kills and tears, further out it only throws.
    /// `harm`: how far it wounds, when that is not for the radius to say; `above`: how far over its place.
    func blast(_ w: CrowdWorld, at p: SIMD3<Float>, radius: Float, strength: Float, harm: Float? = nil, core: Float = 0, above: Float = 2) {
        w.impulse(at: p, radius: radius, strength: strength)
        let f = w.frame, c = f.c, middle = SIMD2(p.x, p.y), reach = harm ?? min(3.5, radius * 0.5), most = min(strength, 4) * 130
        w.movers.shake(p, core + reach, most)
        f.grid.near(middle, core + reach) { j in
            let d = c.place[j] - middle, l = simd_length(d), past = max(0, l - core)
            guard c.flags[j].contains(.alive), minds[j].generation == c.generation[j], Self.isPerson(c.kind[j]), past < reach, c.posture[j] != .dead, c.posture[j] != .working, c.height[j] - p.z > -2, c.height[j] - p.z < above else { return true }
            let damage = Int(most * (1 - past / reach)), way = l > 0.02 ? d / l : f.apart(j, j + 1)
            if damage > 10 { hurt(f, w, j, damage, push: way * min(3.2, Float(damage) / 90), .blast, along: simd_normalize(SIMD3(way.x, way.y, 0.4))) }
            return true
        }
    }

    /// The parts fly, bounce, roll out and lie.
    func scatter(_ f: Frame, _ w: CrowdWorld) {
        let c = f.c, dt = Frame.dt; var k = 0
        while k < limbCount {
            let i = Int(limbs[k].row)
            if limbs[k].held, c.generation[i] == limbs[k].generation { k += 1; continue }
            limbs[k].rest += 1
            guard c.generation[i] == limbs[k].generation, limbs[k].rest < Self.limbRest else { bury(w, k); continue }
            defer { k += 1 }
            let v = SIMD3(c.velocity[i].x, c.velocity[i].y, c.lift[i])
            if v == .zero {
                // What it lay on may be gone.
                if (limbs[k].rest + UInt32(k)) % 16 == 0, f.solids.support([c.place[i].x, c.place[i].y, c.height[i] + 0.1]).z < c.height[i] - 0.1 { c.lift[i] = -0.1 }
                continue
            }
            var u = v; u.z -= Frame.gravity * dt
            let skin: Float = 0.04, from = SIMD3(c.place[i].x, c.place[i].y, c.height[i] + skin); var to = from + u * dt
            let l = simd_distance(from, to)
            if l > 1e-6, let hit = f.solids.trace(from: from, to: to + (to - from) * (skin / l)) {
                let into = simd_dot(u, hit.normal), q = hit.point + hit.normal * skin
                to = f.solids.isSolid(q) ? from : q
                if into < 0 { u = (u - hit.normal * into) * 0.6 - hit.normal * (into * (into < -1 ? 0.3 : 0)) }
                if hit.normal.z > 0.5, simd_length(u) < 0.25 { u = .zero }
            }
            c.place[i] = SIMD2(to.x, to.y); c.height[i] = to.z - skin; c.velocity[i] = SIMD2(u.x, u.y); c.lift[i] = u.z
            c.stride[i] &+= UInt16(min(9000, simd_length(u) * 2200))
            if to.z < -30 { limbs[k].rest = Self.limbRest }
        }
    }
    private func bury(_ w: CrowdWorld, _ k: Int) {
        w.store.remove(BodyID(index: UInt32(limbs[k].row), generation: limbs[k].generation)); limbCount -= 1; limbs[k] = limbs[limbCount]
    }
}

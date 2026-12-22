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
        for k in 0..<freshCount { let i = Int(fresh[k]); if minds[i].act == .dead, c.flags[i].contains(.alive), minds[i].doll == Store.none { flyers[flyerCount] = Int32(i); flyerCount += 1 } }
        freshCount = 0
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
            if dolls[d].still >= 12 || dolls[d].age > 240 { lay(f, i, hip); drop(d); continue }
            d += 1
        }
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
        c.height[i] = f.solids.support(hip).z; minds[i].doll = Store.none
        guard minds[i].act != .dead else {
            // Not half inside a wall, where there is ground to lie on.
            var p = c.place[i]
            for _ in 0..<6 { let (d, away) = f.ground.clearance(p, c.height[i]); if d >= Frame.room { break }; p += away * (Frame.room + 0.02 - d) }
            if f.ground.node(f.ground.cellOf(p), c.height[i]) >= 0, f.ground.clearance(p, c.height[i]).d >= Frame.bare { c.place[i] = p }
            return
        }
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
    private func drop(_ d: Int) {
        let i = Int(dolls[d].row); if minds[i].doll == UInt16(d) { minds[i].doll = Store.none }
        dollCount -= 1; guard d != dollCount else { return }
        dolls[d] = dolls[dollCount]
        for k in 0..<Doll.points { joints[d * Doll.points + k] = joints[dollCount * Doll.points + k]; joints[(Self.maxDolls + d) * Doll.points + k] = joints[(Self.maxDolls + dollCount) * Doll.points + k] }
        minds[Int(dolls[d].row)].doll = UInt16(d)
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

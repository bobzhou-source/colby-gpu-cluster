import simd
import VoxelEngine

// Up the wall, hand over hand, to the people on the roof or behind a window. Whoever is hit up there loses his hold and may take others along.

/// Where the horde can go up to the people on the roofs. Looked for only while it is about, one piece of roof a step.
struct Walls {
    struct Foot { var at: SIMD2<Float>, z: Float, into: SIMD2<Float> }
    struct Siege { var low, high: SIMD2<Float>, first, count: Int }
    private(set) var feet: [Foot] = [], near: [Siege] = []
    /// Per piece of roof, whether any of the living are up there.
    private(set) var busy: [Bool] = []
    private var known: [Siege?] = [], version = -1
    /// Somebody up there still runs as the fight told him to.
    var unsettled = false
    init() { feet.reserveCapacity(16_384); near.reserveCapacity(128); known.reserveCapacity(512); busy.reserveCapacity(512) }

    mutating func look(_ f: Frame, _ w: CrowdWorld) {
        let c = f.c, roofs = w.roofs
        if version != roofs.version { version = roofs.version; feet.removeAll(keepingCapacity: true); known.removeAll(keepingCapacity: true); busy.removeAll(keepingCapacity: true)
            for _ in 0..<roofs.pieces { known.append(nil); busy.append(false) } }
        for k in busy.indices { busy[k] = false }
        for i in 0..<f.rows where RoofView.isUp(c.goal[i]) && c.flags[i].contains(.alive) && c.posture[i] != .dead && !f.traits[Int(c.kind[i].rawValue)].infected {
            if let p = f.roofs.place(UInt16(RoofView.roof(c.goal[i])), c.seat[i]) { busy[Int(p.piece)] = true } }
        near.removeAll(keepingCapacity: true); var looked = false
        for k in busy.indices where busy[k] {
            if known[k] == nil, !looked { looked = true; known[k] = find(f, w, k) }
            if let s = known[k], s.count > 0 { near.append(s) }
        }
    }

    /// The ground below the edge of a piece of roof, every half unit where somebody can stand.
    private mutating func find(_ f: Frame, _ w: CrowdWorld, _ piece: Int) -> Siege {
        let g = f.ground, home = w.roofs.home(piece); guard home < w.truth.machines.count else { return Siege(low: .zero, high: .zero, first: feet.count, count: 0) }
        let low = w.truth.machines[home].low, high = w.truth.machines[home].high, first = feet.count
        let a = g.cellOf([low.x, low.y]), b = g.cellOf([high.x, high.y]); var lo = SIMD2<Float>(repeating: .infinity), hi = -lo
        func mine(_ x: Int, _ y: Int) -> Int? { guard x >= 0, y >= 0, x < g.width, y < g.depth else { return nil }
            let n = w.footing.highNode(y * g.width + x); return n >= 0 && w.roofs.piece(n) == piece ? n : nil }
        for y in a / g.width...b / g.width { for x in a % g.width...b % g.width { guard let n = mine(x, y) else { continue }
            let p = g.center(y * g.width + x), top = Float(g.z[n])
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] where mine(x + dx, y + dy) == nil { let out = SIMD2(Float(dx), Float(dy))
                for far: Float in [0.5, 1, 1.5, 2] { let q = p + out * far, z = f.solids.support([q.x, q.y, top + 0.4]).z
                    guard z < top - 1, z > top - Life.highest else { continue }
                    let m = g.node(g.cellOf(q), z); guard m >= 0, g.clearance(q, z).d >= Frame.room,
                          // A ledge overhead would stop whoever climbs here.
                          f.solids.trace(from: [q.x, q.y, z + 0.6], to: [q.x, q.y, top + 0.7]) == nil else { continue }
                    feet.append(.init(at: q, z: z, into: -out)); lo = simd_min(lo, q); hi = simd_max(hi, q); break } } } }
        return Siege(low: lo - 12, high: hi + 12, first: first, count: feet.count - first)
    }
}

extension Life {
    /// Units a second, how high the horde climbs, and how much faster it goes over the backs of those at the foot.
    static let climbing: Float = 0.9, armsLength: Float = 0.2, highest: Float = 14, heap: Float = 1.8
    /// So many hang on walls at once, bound for a roof or a window. The last third is kept for the roofs.
    static let mostOnWalls = 120
    /// Units a second sideways, and from one height to the next at which somebody looks for a window beside him.
    static let edging: Float = 0.7, storey: Float = 1.6

    /// On a wall, on the way to a roof or a window; not on the backs of others at a low one.
    @inline(__always) func isOnWall(_ f: Frame, _ i: Int) -> Bool { minds[i].act == .climb && (RoofView.isUp(f.c.goal[i]) || minds[i].target >= 0) }

    /// At the foot of a wall with prey on the roof behind it: begins to climb. `into` points at the wall.
    func scale(_ f: Frame, _ w: CrowdWorld, _ i: Int, _ foot: SIMD3<Float>, _ into: SIMD2<Float>, least: Float = 1) -> Bool {
        let c = f.c, p = c.place[i], z = c.height[i]
        guard draw(f, i, 21) % 3 == 0, onWalls < Self.mostOnWalls, !minds[i].has(Mind.arms) else { return false }
        // The first roof cell behind the face of the wall; a parapet may stand between.
        for far: Float in [0.35, 0.7, 1.05] {
            let q = SIMD2(foot.x, foot.y) + into * far, n = w.footing.highNode(f.ground.cellOf(q)); guard n >= 0, f.ground.clear[n] >= 60 else { continue }
            let top = Float(f.ground.z[n]); guard top > z + least, top < z + Self.highest, let piece = w.roofs.piece(n), piece < walls.busy.count, walls.busy[piece] else { return false }
            let k = w.roofs.home(piece)
            // Straight up in the open, with no balcony overhead.
            guard f.solids.trace(from: [p.x, p.y, z + 0.6], to: [p.x, p.y, top + 0.7]) == nil else { return false }
            order(f, i, .zero); c.flags[i].insert(.limp); c.posture[i] = .climbing; c.velocity[i] = .zero; f.turn(i, into, 1)
            minds[i].act = .climb; minds[i].post = [top, z]; minds[i].target = -1; onWalls += 1; c.goal[i] = RoofView.goal(k); c.seat[i] = Seat.none
            return true
        }
        return false
    }

    /// Half the horde about a building with people on its roof spreads out along its walls and goes up there. False for everyone else.
    func mount(_ f: Frame, _ w: CrowdWorld, _ i: Int) -> Bool {
        let c = f.c, own = f.keyed.bits(i, c.generation[i], 0, .post); guard own & 1 == 0, !walls.near.isEmpty else { return false }
        let p = c.place[i], z = c.height[i], r = f.keyed.bits(i, c.generation[i], f.step >> 8, .post)
        for s in walls.near where p.x > s.low.x && p.y > s.low.y && p.x < s.high.x && p.y < s.high.y {
            var best = -1, near = Float.infinity
            for t in 0..<4 { let k = s.first + Int((r >> UInt64(8 + t * 12)) & 4095) % s.count, d = simd_distance(walls.feet[k].at, p)
                if d < near, abs(walls.feet[k].z - z) < 1.5 { near = d; best = k } }
            guard best >= 0 else { continue }
            let foot = walls.feet[best]
            if near < 0.45 {
                let chest = SIMD3(p.x, p.y, z + 0.42)
                f.turn(i, foot.into, 0.6); order(f, i, (foot.at - p) * 2 + foot.into * 0.3); c.posture[i] = .striking
                if let hit = f.solids.trace(from: chest, to: chest + SIMD3(foot.into.x, foot.into.y, 0) * 0.8), abs(hit.normal.z) < 0.5 { _ = scale(f, w, i, hit.point, foot.into) }
                return true
            }
            guard f.open(p, z, to: foot.at) else { continue }
            let way = (foot.at - p) / near; order(f, i, way * f.traits[Int(c.kind[i].rawValue)].run * 0.8); f.turn(i, way, 0.5); return true
        }
        return false
    }

    /// Hands and feet on the wall: in to it where it falls back, and out round what juts from it, a little at a time.
    func cling(_ f: Frame, _ i: Int) {
        let c = f.c, into = f.facing(i), p = c.place[i], z = c.height[i]; var gap = Float.infinity
        for up: Float in [0.08, 0.45, 0.8] { let from = SIMD3(p.x, p.y, z + up)
            if let hit = f.solids.trace(from: from, to: from + SIMD3(into.x, into.y, 0)) { gap = min(gap, simd_dot(SIMD2(hit.point.x, hit.point.y) - p, into)) } }
        if gap < .infinity { c.place[i] = p + into * max(-0.04, min(0.04, gap - Self.armsLength)) }
    }

    /// One step further up. Nobody climbs through the one above.
    func haul(_ f: Frame, _ w: CrowdWorld, _ i: Int) {
        let c = f.c, z = c.height[i], isUp = RoofView.isUp(c.goal[i]); var blocked = false, below = 0; onWalls += 1
        let aim = isUp ? nil : w.windows.spot(minds[i])
        if let aim {
            minds[i].post.x = aim.z
            if w.windows.arrived(minds[i]) { cling(f, i); return }
            // Up where he is, and across once he is nearly as high.
            let to = SIMD2(aim.x, aim.y) - c.place[i], l = simd_length(to)
            if l > 1e-3, z > aim.z - 1.2 - l * 1.3 { c.place[i] += to * min(1, Self.edging * Frame.dt / l) }
            if let d = w.windows.miss(minds[i], c.place[i], z), abs(d.u) < 0.05, abs(d.up) < 0.02, abs(d.out) < 0.3 { w.windows.arrive(&minds[i]); cling(f, i); return }
        }
        let p = c.place[i], top = minds[i].post.x
        f.grid.near(p, 0.15) { j in
            guard j != i, c.posture[j] != .dead, simd_distance_squared(c.place[j], p) < 0.0225 else { return true }
            let d = c.height[j] - z
            if minds[j].act == .climb, d > 0 || d == 0 && j < i, d < 0.5 { blocked = true }
            if d <= 0 { below += 1 }
            return true
        }
        // Whoever hid up there is gone: no reason to go on.
        if isUp { guard f.roofs.prey[RoofView.roof(c.goal[i])] > 0 else { drop(f, i, .zero); return } }
        // Nothing more to be had at the window: they let go one after another.
        else if aim == nil { if draw(f, i, 24) % 12 == 0 { drop(f, i, .zero) }; return }
        if z > top, aim != nil { c.height[i] = max(top, z - Self.climbing * Frame.dt); c.stride[i] &+= 1300; cling(f, i); return }
        guard !blocked else { return }
        let onBacks = below > 1 && z - minds[i].post.y < 1.2
        c.height[i] = z + Self.climbing * (onBacks ? Self.heap : 1) * Frame.dt; c.stride[i] &+= 1300; cling(f, i)
        if aim != nil { c.height[i] = min(top, c.height[i]); return }
        if Int((z - minds[i].post.y) / Self.storey) != Int((c.height[i] - minds[i].post.y) / Self.storey), w.windows.pass(f, w, i) { return }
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
            if j != i, isOnWall(f, j), c.height[j] < z, c.posture[j] != .dead, simd_distance_squared(c.place[j], p) < 0.2, draw(f, j, 22) & 1 == 0 { let_go(j, .zero) }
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
    func roofs(_ f: Frame, _ w: CrowdWorld) {
        let c = f.c; guard tally.horde > 0 || walls.unsettled else { return }
        walls.unsettled = tally.horde > 0; walls.look(f, w)
        for i in 0..<f.rows where RoofView.isUp(c.goal[i]) && c.flags[i].contains(.alive) && c.posture[i] != .dead {
            let k = RoofView.roof(c.goal[i])
            guard c.flags[i].isDisjoint(with: [.limp, .airborne, .stray]) else { if side(f, i) != 1 { walls.unsettled = true }; continue }
            if side(f, i) == 1 {
                guard minds[i].act == .none, c.posture[i] != .down, c.posture[i] != .rising else { continue }
                if f.roofs.prey[k] == 0 { if f.step % 30 == 0 { c.goal[i] = Store.none; c.flags[i].remove(.ordered); c.flags[i].insert(.stray) } } else { chase(f, w, i) }
            } else if !Self.isArmed(c.kind[i]), c.flags[i].contains(.ordered) || f.roofs.horde[k] > 0 {
                guard minds[i].act == .none, c.posture[i] != .down, c.posture[i] != .rising else { walls.unsettled = true; continue }
                // Looking round among a whole horde is dear: a quarter of them look each step, the others keep running as they were.
                if f.roofs.horde[k] > 0, (f.step &+ UInt64(i)) & 3 != 0 || flee(f, i) { walls.unsettled = true; continue }
                if c.flags[i].contains(.ordered) { c.flags[i].remove([.ordered, .lingering]); c.wish[i] = .zero; c.timer[i] = 0; c.posture[i] = .standing }
            }
        }
    }

    /// No paths lead about on a roof: straight at the nearest of the living up there.
    private func chase(_ f: Frame, _ w: CrowdWorld, _ i: Int) {
        guard (f.step &+ UInt64(i)) & 3 == 0 else { return }
        let c = f.c, p = c.place[i], z = c.height[i]; var near: Float = 12, best = -1
        f.grid.near(p, 12) { j in
            guard side(f, j) != 1, Self.isPerson(c.kind[j]), c.posture[j] != .dead, abs(c.height[j] - z) < 1.6 else { return true }
            let d = simd_distance(p, c.place[j]); if d < near { near = d; best = j }
            return true
        }
        guard best >= 0, near > 0.05 else { order(f, i, .zero); return }
        let way = (c.place[best] - p) / near
        // Held up at a step in the roof: over it, hand over hand.
        if near > 0.8, simd_length_squared(c.velocity[i]) < 0.04, let hit = f.solids.trace(from: [p.x, p.y, z + 0.3], to: [p.x + way.x * 0.8, p.y + way.y * 0.8, z + 0.3]), abs(hit.normal.z) < 0.5,
           scale(f, w, i, hit.point, -SIMD2(hit.normal.x, hit.normal.y), least: 0.3) { return }
        order(f, i, way * f.traits[Int(c.kind[i].rawValue)].pace); f.turn(i, way, 0.4); c.posture[i] = .walking
    }

    /// As far as the roof goes. Cornered people run along the edge; nobody jumps off. False when none of the horde is near.
    private func flee(_ f: Frame, _ i: Int) -> Bool {
        let c = f.c, p = c.place[i], z = c.height[i]; var away = SIMD2<Float>.zero, nearest: Float = 15
        f.grid.near(p, 15.0) { j in
            guard side(f, j) == 1, c.posture[j] != .dead, abs(c.height[j] - z) < 0.6 else { return true }
            let d = p - c.place[j], l = simd_length(d); if l < 15.0 { nearest = min(nearest, l); if l > 0.01 { away += d / (l * l) } }
            return true
        }
        guard nearest < 15.0 else { return false }
        let l = simd_length(away), run = f.traits[Int(c.kind[i].rawValue)].run; away = l > 1e-4 ? away / l : f.facing(i)
        order(f, i, f.alongEdge(p, z, away) * run); c.posture[i] = .running; c.flags[i].remove(.lingering); return true
    }
}

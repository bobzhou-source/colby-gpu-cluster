import simd
import VoxelEngine

/// Hand to hand: reach, wind-up, contact at one moment, grab, bite, break free. And what a crowd of the infected does to a wall.
extension Life {
    /// Steps from raising the arms to contact, after a miss or a blow, from grip to bite, and lying in wait before turning.
    static let windup = 10, recovery = 15, bite = 24
    /// Of a hundred who are bitten while one holds them, how many go to the ground; what a bite does to a soldier there; of a hundred
    /// tries, how many shake one pair of hands off.
    static let falling: UInt64 = 85, teeth = 80, freed = 22
    static let arm: Float = 0.5, hold: Float = 0.62

    func melee(_ f: Frame, _ w: CrowdWorld) {
        onWalls = 0
        for k in 0..<busyCount { let i = Int(busy[k]); act(f, w, i); if minds[i].has(Mind.legs) { creep(f, i) } }
        invite(f)
        for k in 0..<armedCount where f.c.flags[Int(armed[k])].contains(.fighting) { shove(f, w, Int(armed[k])) }
        besiege(f, w)
    }

    private func act(_ f: Frame, _ w: CrowdWorld, _ i: Int) {
        let c = f.c
        guard minds[i].act != .dead, minds[i].act != .limp, minds[i].act != .reload else { return }
        if minds[i].act == .climb { if isOnWall(f, i) { haul(f, w, i) } else { climb(f, i) }; return }
        if minds[i].act == .hauled || minds[i].act == .mount { return }        // The window has them, or the car.
        if !c.flags[i].isDisjoint(with: [.airborne, .stray, .limp]) || c.posture[i] == .down || c.posture[i] == .rising {
            letGo(f, i); if minds[i].act != .none { dismiss(f, i) }
            return
        }
        if minds[i].clock > 0 { minds[i].clock -= 1 }
        let done = minds[i].clock == 0
        switch minds[i].act {
        case .none: if side(f, i) == 1 { reach(f, i) }
        case .windup:
            order(f, i, .zero); c.posture[i] = .striking
            if let j = target(f, i) { f.turn(i, c.place[j] - c.place[i], 0.2) }
            if done { contact(f, w, i) }
        case .grabbing:
            guard let j = target(f, i), minds[j].act == .held, simd_distance(c.place[i], c.place[j]) < Self.hold else { letGo(f, i); begin(f, i, .recover, Self.recovery); return }
            let to = c.place[j] - c.place[i]
            f.turn(i, to, 0.4); order(f, i, to * 1.5); c.posture[i] = .striking
            if done { sink(f, w, i, j) }
        case .held: struggle(f, i)
        case .feeding: feed(f, w, i)
        case .dragging: drag(f, i, done)
        case .dragged: if !(helper(f, i)) { release(f, i) }
        case .recover, .stagger, .shove:
            order(f, i, .zero)
            if minds[i].act == .stagger { c.posture[i] = .staggered }
            if done { dismiss(f, i); c.posture[i] = .standing }
        default: break
        }
    }

    /// The nearest living body within arm's length, with nothing solid in between.
    private func reach(_ f: Frame, _ i: Int) {
        let c = f.c, p = c.place[i], z = c.height[i]
        var best = -1, near = Self.arm
        f.grid.near(p, Self.arm) { j in
            guard j != i, !f.isOwn(j), Self.isPerson(c.kind[j]), side(f, j) != 1, c.flags[j].isDisjoint(with: [.limp, .airborne]), abs(c.height[j] - z) < 0.6 else { return true }
            let d = simd_distance(p, c.place[j]); if d < near { near = d; best = j }
            return true
        }
        guard best >= 0, isOpen(f, i, best) else { return }
        watch(f, i, best); order(f, i, .zero); begin(f, i, .windup, Self.windup + Int(draw(f, i, 3) % 5))
    }

    @inline(__always) func isOpen(_ f: Frame, _ i: Int, _ j: Int) -> Bool {
        let c = f.c
        // Two people with a car between them do not reach each other.
        if f.movers.count > 0, f.movers.hides(SIMD3(c.place[i].x, c.place[i].y, c.height[i] + 0.3), SIMD3(c.place[j].x, c.place[j].y, c.height[j] + 0.3)) { return false }
        if f.ground.clear[f.ground.cellOf(c.place[i])] > 256 { return true }     // No wall within reach.
        return f.solids.trace(from: SIMD3(c.place[i].x, c.place[i].y, c.height[i] + 0.42), to: SIMD3(c.place[j].x, c.place[j].y, c.height[j] + 0.42)) == nil
    }

    /// The moment the arms arrive: whoever has stepped aside meanwhile is missed.
    private func contact(_ f: Frame, _ w: CrowdWorld, _ i: Int) {
        let c = f.c
        begin(f, i, .recover, Self.recovery)
        guard let j = target(f, i), c.flags[j].isDisjoint(with: [.limp, .airborne]) else { return }
        let to = c.place[j] - c.place[i], far = simd_length(to)
        guard far < Self.arm, abs(c.height[j] - c.height[i]) < 0.6, far < 0.05 || simd_dot(f.facing(i), to) > 0.6 * far, isOpen(f, i, j) else { return }
        w.note(.strike(at: SIMD3(c.place[j].x, c.place[j].y, c.height[j] + 0.4), force: 0.3))
        // Only an arm on that side can hold; with neither there is nothing left to strike with.
        guard !minds[i].has(Mind.arms) || minds[i].marks & Mind.arms != Mind.arms else { return }
        let face = f.facing(i), hand = face.x * to.y - face.y * to.x > 0 ? Part.leftArm : .rightArm
        let busyHands = minds[j].act == .held && minds[j].grip >= 3 || minds[i].has(hand.mark)
        if draw(f, i, 4) % 100 < 60, !busyHands {
            if minds[j].act == .grabbing { letGo(f, j) }
            if minds[j].act != .held { minds[j].marks &= ~Mind.pinned }
            minds[j].grip += 1; minds[j].act = .held; minds[j].clock = 0; minds[j].stoop = 0
            order(f, j, .zero); c.posture[j] = .grabbed
            begin(f, i, .grabbing, Self.bite)
        } else { hurt(f, w, j, 30, push: far > 0.05 ? to / far * 0.8 : .zero, .claw) }
    }

    /// Teeth: infection starts here and nowhere else.
    private func sink(_ f: Frame, _ w: CrowdWorld, _ i: Int, _ j: Int) {
        tally.bites += 1
        // Those who stand for a gigabyte turn nobody and are not turned: their number is measured.
        if f.c.infection[j] == 0, w.sides.group(i, f.c.generation[i]) == nil, w.sides.group(j, f.c.generation[j]) == nil { f.c.infection[j] = 1 }
        let to = f.c.place[j] - f.c.place[i], far = simd_length(to), z = f.c.height[j] + (minds[j].has(Mind.pinned) ? 0.14 : 0.48)
        hurt(f, w, j, minds[j].has(Mind.pinned) && Self.isArmed(f.c.kind[j]) ? Self.teeth : 45, push: .zero, .bite, at: SIMD3(f.c.place[j].x, f.c.place[j].y, z), along: far > 0.01 ? SIMD3(to.x, to.y, 0) / far : [0, 0, -1])
        minds[i].bleed(3)
        guard f.c.posture[j] != .dead, minds[j].act == .held else { letGo(f, i); begin(f, i, .recover, Self.recovery * 2); return }
        // Down they go together, and it does not let go again by itself.
        if !minds[j].has(Mind.pinned), minds[j].grip > 1 || draw(f, j, 13) % 100 < Self.falling { minds[j].marks |= Mind.pinned; tally.pulled += 1 }
        if minds[j].has(Mind.pinned) { begin(f, i, .grabbing, Self.bite) } else { letGo(f, i); begin(f, i, .recover, Self.recovery * 2) }
    }

    /// Three tries a second to tear loose; harder with more hands on, easier for the trained.
    private func struggle(_ f: Frame, _ i: Int) {
        let c = f.c
        let down = minds[i].has(Mind.pinned)
        c.posture[i] = down ? .pinned : .grabbed; order(f, i, .zero); c.stride[i] &+= 2600
        if minds[i].grip == 0 { rise(f, i, 5); return }
        guard (f.step &+ UInt64(i)) % 10 == 0 else { return }
        let odds = Self.freed / (Int(minds[i].grip) * (down ? 2 : 1))
        guard draw(f, i, 5) % 100 < UInt64(odds) else { return }
        f.grid.near(c.place[i], Self.hold) { k in
            guard minds[k].act == .grabbing, Int(minds[k].target) == i, minds[k].targetGeneration == c.generation[i] else { return true }
            let away = c.place[k] - c.place[i], l = simd_length(away)
            reel(f, k, down ? 30 : 18)
            c.velocity[k] += (l > 0.01 ? away / l : f.apart(k, i)) * 1.6
            return true
        }
        minds[i].grip = 0; rise(f, i, 4)
    }
    /// Free again. From the ground that takes a moment, and one limps away from it.
    private func rise(_ f: Frame, _ i: Int, _ steps: Int) {
        begin(f, i, .stagger, steps); guard minds[i].has(Mind.pinned) else { return }
        minds[i].marks = minds[i].marks & ~Mind.pinned | Mind.lame; f.c.posture[i] = .staggered; minds[i].clock = 16
    }

    /// Without legs the horde comes on by the arms.
    private func creep(_ f: Frame, _ i: Int) {
        let c = f.c
        guard c.flags[i].isDisjoint(with: [.airborne, .stray, .limp]), c.posture[i] != .dead, c.posture[i] != .down, c.posture[i] != .rising else { return }
        c.posture[i] = .crawling
        guard minds[i].act == .none else { return }
        if (f.step &+ UInt64(i)) & (Frame.think - 1) == 0 || !c.flags[i].contains(.ordered) {
            var (way, _) = f.hunt(i, c.place[i], c.height[i], f.traits[Int(c.kind[i].rawValue)], 0.5), gone = (minds[i].marks & Mind.arms).nonzeroBitCount
            // The scent is too coarse for the last few arm's lengths: whom it can see it crawls at.
            let p = c.place[i]; var near: Float = 3
            f.grid.near(p, 3) { j in
                guard Self.isPerson(c.kind[j]), side(f, j) != 1, !c.flags[j].contains(.limp), abs(c.height[j] - c.height[i]) < 0.6 else { return true }
                let to = c.place[j] - p, d = simd_length(to); if d < near, d > 0.05 { near = d; way = to / d }
                return true
            }
            // The last stretch is a lunge: people keep each other at a distance that creeping never closes.
            order(f, i, way * (gone == 0 ? 0.34 : gone == 1 ? 0.2 : 0.07) * (near < 1 ? 2.2 : 1)); f.turn(i, way, 0.5)
        }
        // Stroke by stroke, however little it gets on.
        c.stride[i] &+= 900
    }

    /// Someone armed uses the butt of the weapon on whoever is too close to shoot.
    private func shove(_ f: Frame, _ w: CrowdWorld, _ i: Int) {
        let c = f.c
        guard minds[i].act == .none, minds[i].cooldown == 0, c.flags[i].isDisjoint(with: [.limp, .airborne, .stray]), let j = target(f, i), minds[j].act != .stagger else { return }
        let to = c.place[j] - c.place[i], far = simd_length(to)
        guard far < Self.arm, far > 0.02, isOpen(f, i, j) else { return }
        begin(f, i, .shove, 9); c.posture[i] = .striking
        hurt(f, w, j, 55, push: to / far * 2.2, .crush)
        if c.posture[j] != .dead { letGo(f, j); reel(f, j, 14) }
    }

    // MARK: Against walls

    /// One in eight of the infected at a time: is prey just behind something? Then lean on it, tear at it, or go over the top.
    private func besiege(_ f: Frame, _ w: CrowdWorld) {
        guard tally.horde > 0 else { return }
        let c = f.c
        var i = Int(f.step & 7)
        while i < f.rows {
            defer { i += 8 }
            guard c.flags[i].contains(.alive), f.traits[Int(c.kind[i].rawValue)].infected, minds[i].act == .none, !minds[i].has(Mind.legs), !RoofView.isUp(c.goal[i]), f.traits[Int(c.kind[i].rawValue)].mass < 100,
                  c.flags[i].isDisjoint(with: [.airborne, .stray, .limp, .fighting]), c.posture[i] != .down, c.posture[i] != .rising else { continue }
            if mount(f, w, i) { continue }
            let p = c.place[i], z = c.height[i], cell = f.ground.cellOf(p)
            // Only those against a wall that are getting nowhere, or were already sent there.
            let sent = c.flags[i].contains(.ordered)
            guard sent || (f.ground.clear[cell] < 300 && simd_length_squared(c.velocity[i]) < 0.09) else { continue }
            var way = SIMD2<Float>.zero
            map.search(p, 1, rings: 2) { q, _ in
                way = map.low + (SIMD2(Float(q.x), Float(q.y)) + 0.5) * Self.mapCell - p; return false
            }
            let l = simd_length(way)
            guard l > 0.5 else { if sent { dismiss(f, i) }; continue }
            way /= l
            let chest = SIMD3(p.x, p.y, z + 0.42), hit = f.solids.trace(from: chest, to: chest + SIMD3(way.x, way.y, 0) * min(l, 6))
            guard let hit, abs(hit.normal.z) < 0.5 else { if sent { dismiss(f, i) }; continue }
            order(f, i, way * 0.9); f.turn(i, way, 0.6)
            let gap = simd_distance(SIMD2(hit.point.x, hit.point.y), p)
            guard gap < 0.62 else { continue }
            c.posture[i] = .striking
            let into = -SIMD2(hit.normal.x, hit.normal.y)
            if scale(f, w, i, hit.point, into) { continue }
            let behind = f.density.around(p, without: SIMD4(1, 0, 0, 1)).value.x
            if behind > 4, let top = ledge(f, hit.point + SIMD3(into.x, into.y, 0) * 0.1, z), draw(f, i, 6) % 6 == 0 {
                // On the backs of the others and over.
                order(f, i, .zero); c.flags[i].insert(.limp); c.posture[i] = .climbing; c.velocity[i] = into; f.turn(i, into, 1)
                minds[i].act = .climb; minds[i].post = [top, 0]; minds[i].clock = 60; minds[i].target = -1
                continue
            }
            // One alone does no more than the wall shrugs off; weight behind it adds up.
            if hit.material.isWeak { wear(f, at: hit.point, inward: SIMD3(into.x, into.y, 0), hit.material, hit.instance, 10 + 3 * behind * behind, hole: 0, door: z) }
        }
    }

    /// Straight up the face of the wall, then a jump across its top.
    private func climb(_ f: Frame, _ i: Int) {
        let c = f.c, p = c.place[i]
        minds[i].clock -= 1; c.height[i] += 1.5 * Frame.dt
        let over = c.height[i] > minds[i].post.x + 0.05
        guard over || minds[i].clock == 0 || f.solids.isSolid([p.x, p.y, c.height[i] + 0.65]) else { return }
        dismiss(f, i); c.flags[i].remove(.limp); c.flags[i].insert(.airborne)
        c.velocity[i] *= over ? 1.7 : 0; c.lift[i] = over ? 1.3 : 0
    }

    /// Top of a low wall that a pile of bodies can reach, or nil.
    private func ledge(_ f: Frame, _ p: SIMD3<Float>, _ z: Float) -> Float? {
        let top = f.solids.support([p.x, p.y, z + 1.6]).z
        return top < z + 1.5 && top > z + 0.35 ? top : nil
    }
}

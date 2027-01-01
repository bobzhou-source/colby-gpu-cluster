import Foundation
import simd
import VoxelEngine

extension Frame {
    /// One body's step: what it wants, what the crowd lets it do, where that leaves it.
    @inline(__always) func move(_ i: Int) {
        var flags = c.flags[i]
        guard flags.contains(.alive), !isOwn(i) else { return }
        var trait = traits[Int(c.kind[i].rawValue)]
        if trait.mass > 100 { return }
        if flags.contains(.limp) { return sink(i) }
        if impulseCount > 0, !flags.contains(.airborne), thrown(i, trait) { return }
        if flags.contains(.airborne) { return fly(i) }
        if flags.contains(.stray) { return stray(i) }

        if c.gait[i].raise > 0, c.gait[i].top != c.height[i] { c.gait[i].level() }
        // The ground's height; the feet may be on something that lies on it.
        let dt = Self.dt, p = c.place[i], z = c.height[i] - c.gait[i].raise, v = c.velocity[i], g = c.generation[i], me = keyed.bits(i, g, 0, .pace), lead = leader(i)
        // Four lifelong traits: pace, the side of the street, nerve, and how close to a goal is close enough.
        let vigour = Float((lead == i ? me : keyed.bits(lead, c.generation[lead], 0, .pace)) & 0xFFFF) * (1 / 65536), side = Float(me >> 16 & 0xFFFF) * (2 / 65536) - 1
        let nerve = Float(me >> 32 & 0xFFFF) * (1 / 65536), ease = Float(me >> 48) * (1 / 65536)
        let shown = bearing(i)
        var posture = c.posture[i], way = SIMD2<Float>.zero, speed: Float = 0

        let sick = trait.infected       // Whoever turns only now still has the push of the healthy.
        if c.infection[i] > 0, !trait.infected { posture = sicken(i, posture); trait = traits[Int(c.kind[i].rawValue)] }
        if posture == .down || posture == .rising {
            if c.infection[i] == 0 || trait.infected {
                if c.timer[i] > 0 { c.timer[i] -= 1 } else if posture == .down, c.gait[i].load > 0 {      // Nobody gets up with others on his back.
                } else if posture == .down { posture = .rising; c.timer[i] = 18 } else { posture = .standing }
            }
        } else if flags.contains(.ordered) || (step &+ UInt64(i)) & (Self.think - 1) != 0 {      // Not its turn to think.
            let w = c.wish[i]
            if w != .zero {
                let u = SIMD2(Float(w.x), Float(w.y)) * (1 / 4096); speed = simd_length(u); way = u * (1 / speed)
                if posture == .standing, flags.contains(.ordered) || flags.isDisjoint(with: .holding | .lingering) { posture = .walking }
            }
        } else if trait.infected {
            (way, speed) = hunt(i, p, z, trait, vigour)
            posture = flags.contains(.fighting) ? .striking : .walking
            if flags.contains(.fighting) { speed *= 0.35 }
            wish(i, way, speed)
        } else if flags.contains(.holding) {
            let m = mood.at(p), toward = SIMD2(m.dx.x, m.dy.x)
            posture = m.value.x > 0.05 ? .aiming : .standing
            if posture == .aiming, simd_length_squared(toward) > 1e-8 { turn(i, toward, 0.5) }
            c.wish[i] = .zero
        } else {
            (way, speed) = live(i, lead, p, z, trait, vigour, nerve, ease, &flags, &posture)
            if c.infection[i] >= 45 { speed *= 0.4; posture = .staggered }
            wish(i, way, speed)
        }

        // A car that has waited long enough gets its lane.
        if movers.count > 0, !trait.infected, posture != .down, posture != .rising, posture != .working, flags.isDisjoint(with: .ordered | .holding | .fighting), let a = movers.aside(p, z, trait.radius, way) {
            way = a.way; speed = a.isIn ? max(speed, trait.pace) : way == .zero ? 0 : speed; if a.isIn, posture != .running { posture = .walking } }

        // The crowd: what is around, and what lies ahead to the left and right.
        let near = density.around(p, without: SIMD4(1, shown.x, shown.y, trait.infected ? 1 : 0))
        let hull = movers.out(p, z, trait.radius, ground)
        // Four legs, and whoever kneels, lies, sits or is held, get along without steps.
        // Under the weight of others the knees bend, and now and then they give.
        if c.gait[i].load > 0 || c.gait[i].sag > 0 { c.gait[i].sag += (min(2, c.gait[i].load) * 0.055 - c.gait[i].sag) * 0.2; if c.gait[i].sag < 0.004 { c.gait[i].sag = 0 }
            if c.gait[i].load > 0, posture == .walking || posture == .standing, keyed.unit(i, g, step, .stumble) < 0.0015 * c.gait[i].load { posture = .down; c.timer[i] = 45 } }
        let upright: Bool = switch posture { case .standing, .walking, .running, .aiming, .striking, .staggered: c.kind[i] != .dog; default: false }
        if upright, c.gait[i].seen != UInt32(truncatingIfNeeded: step &- 1) || simd_distance(p, c.gait[i][c.gait[i].stance]) > 1.2 { c.gait[i].stand(at: p, facing: facing(i)) }
        if upright { c.gait[i].seen = UInt32(truncatingIfNeeded: step) }
        if speed == 0, near.value.x < 0.15, simd_length_squared(v) < 1e-4, hull == nil, !upright || !c.gait[i].walking, !c.gait[i].isRaised {       // Standing about with room to spare.
            c.velocity[i] = .zero; c.posture[i] = posture; c.flags[i] = flags; return
        }
        // Well away from walls the exact distance does not matter.
        let cell = ground.cellOf(p), open = ground.clear[cell] > 330 && abs(Float(ground.z[cell]) - z) < 0.3
        let wall = open ? (d: Float(1), away: SIMD2<Float>.zero) : ground.clearance(p, z)
        if speed > 0, movers.count > 0 { way = movers.round(p, z, way, i & 1 == 0); let l = simd_length(way); way = l > 1e-3 ? way / l : .zero }
        speed *= grip
        var want = SIMD2<Float>.zero, against: Float = 0
        // Held up for a second or two, people turn their shoulders: they take less room and push through slowly.
        let sidling: Float = speed > 0 && !trait.infected && flags.isDisjoint(with: .lingering | .holding) && posture != .running ? min(1, Float(c.timer[i]) * (1 / 15)) : 0
        if speed > 0 {
            let left = SIMD2(-way.y, way.x), ahead = p + way * (0.9 + 0.25 * speed)
            let a = density.glance(ahead + left * 0.45), b = density.glance(ahead - left * 0.45)
            @inline(__always) func trouble(_ s: SIMD4<Float>) -> Float {
                let along = (s.y * way.x + s.z * way.y) / speed      // People already going our way are little trouble, oncoming ones a lot.
                return max(0, s.x - 0.8 * max(-s.x, min(s.x, along)))
            }
            let ta = trouble(a), tb = trouble(b)
            // Oncoming people, near or further off: keep right, the more of them the more, so two streams sort into lanes.
            let far = density.glance(p + way * 2.8 + left * 0.3)
            let oncoming = -((a.y + b.y + far.y) * way.x + (a.z + b.z + far.z) * way.y)
            var lean = max(-0.9, min(0.9, (tb - ta) * 0.25))
            if oncoming > 0.05 { against = min(1, oncoming); lean -= min(0.7, 0.15 + 0.5 * oncoming) } else { lean += side * 0.2 * min(1, max(0, wall.d - 0.5)) }
            var turned = way + left * lean
            if wall.d < 0.75 {
                let into = simd_dot(turned, wall.away)
                if into < 0 { turned -= wall.away * into * min(1, (0.75 - wall.d) / 0.4) }
            }
            let l = simd_length(turned)
            // Over the others nobody is in the way, but every step up costs.
            let g = c.gait[i], aloft = g.raise > Self.over / 2
            if !aloft { speed *= max(0.12 + 0.33 * sidling, 1 - min(ta, tb) * (1 / Self.packed)) }
            speed *= 1 - 0.3 * min(2, g.load)
            // A horde goes over its own faster than it walks.
            if g.scrambles { speed *= Self.scramble } else if g.isRaised { speed *= 1 - min(0.5, abs(g.aimZ - g.z[Int(g.stance)]) * 1.5) }
            want = l > 1e-3 ? turned / l * speed : .zero
        }
        var u = v + (want - v) * (dt / trait.ease)
        // From high pressure to low. Overdamped: it moves a body and leaves no swing behind.
        // The second bound is what one step can settle without overshooting on this lattice.
        var give = near.slope * -min(0.12 / (1 + 0.4 * near.value.x) + 0.05 * max(0, near.value.x - 4), 1.5 / max(1, near.value.x))
        give *= 1 - 0.6 * sidling; if c.gait[i].raise > Self.over / 2 { give = .zero }
        // Among people coming the other way pressure may slow a body but never stop it, or two streams would lock.
        if against > 0 { let back = simd_dot(give, way), most = -speed * (1 - 0.6 * against); if back < most { give += way * (most - back) } }
        let g2 = simd_length_squared(give); if g2 > 1.44 { give *= 1.2 / g2.squareRoot() }
        // Shoulder to shoulder, one is carried along.
        let carried = near.value.x > 3 && near.value.y * way.x + near.value.z * way.y >= 0, flow = carried ? SIMD2(near.value.y, near.value.z) / near.value.x : .zero
        var moved: SIMD2<Float>, aim = want + give
        if upright {
            // The crowd's pressure is something to step away from; only the feet move the body.
            if carried { aim += (flow - aim) * min(0.5, 0.08 * (near.value.x - 3)) }
            var at = p; u = v; c.gait[i].step(&at, &u, want: aim, facing: facing(i), ease: trait.ease, shoved: trait.infected || flags.contains(.fighting)); moved = at - p
        } else {
            if carried { u += (flow - u) * min(0.12, 0.02 * (near.value.x - 3)) }
            moved = (u + give) * dt; aim = u
        }
        if sick || flags.contains(.fighting) {
            // Shoved, nobody leaves his planted foot behind: he is held there until the next one is down.
            let push = SIMD2(Float(c.push[i].x), Float(c.push[i].y)); var to = p + moved + push
            if upright { let foot = c.gait[i][c.gait[i].stance], d = to - foot, l = simd_length(d), most = max(c.gait[i].raise > 0.12 ? 0.23 : Gait.tether(speed), simd_distance(p + moved, foot)); if l > most { to = foot + d * (most / l) } }
            moved = to - p
        }
        let m2 = simd_length_squared(moved); if m2 > 0.0196 { moved *= 0.14 / m2.squareRoot() }

        // Walls: slide along, never in.
        var q = p + moved
        var there = open ? wall : ground.clearance(q, z)
        for _ in 0..<3 where there.d < Self.room {
            q += there.away * (Self.room - there.d + 0.002)
            let into = simd_dot(u, there.away); if into < 0 { u -= there.away * into }
            there = ground.clearance(q, z)
        }
        if there.d < Self.bare {
            if wall.d >= Self.bare { q = p; u = .zero } else { settle(i); flags = c.flags[i]; q = c.place[i]; u = .zero }
        }
        // And never in a car, however it came to be there.
        if let o = movers.out(q, z, trait.radius, ground) { q = o; let e = o - p; if simd_dot(u, e) < 0 { u = .zero } }
        let n = ground.node(ground.cellOf(q), z)
        let low = n >= 0 ? z + max(-0.06, min(0.06, Float(ground.z[n]) - z)) : z
        if !upright, c.gait[i].raise > 0 { c.gait[i].sink() }
        c.height[i] = low + c.gait[i].raise; c.gait[i].top = c.height[i]
        c.place[i] = q; c.velocity[i] = u
        let pace = simd_length(u)
        if upright {
            if simd_length_squared(want) > 0.0144, !flags.contains(.ordered) { turn(i, want, 0.25) }
            if c.gait[i].walking { c.stride[i] = UInt16(c.gait[i].phase * 65535) }
            if posture == .walking, !c.gait[i].walking, !flags.contains(.ordered) { posture = .standing }
        } else if pace > 0.12 { if !flags.contains(.ordered) { turn(i, aim, 0.25) }; c.stride[i] &+= UInt16(min(8000, pace * dt * 65536 / 0.75)) }
        if !upright, posture == .walking, pace < 0.08, !flags.contains(.ordered) { posture = .standing }
        c.posture[i] = posture; c.flags[i] = flags
    }

    /// Whoever lies on others comes down with them.
    @inline(__always) func sink(_ i: Int) {
        guard c.gait[i].raise > 0, c.gait[i].top == c.height[i] else { return }
        let low = c.height[i] - c.gait[i].raise; c.gait[i].sink(); c.height[i] = low + c.gait[i].raise; c.gait[i].top = c.height[i]
    }

    /// People per square unit when nobody can walk. Shoulders are 0.28 across, so about half of what would physically fit.
    static let packed: Float = 8
    /// Bodies think in turns, 7.5 times a second.
    static let think: UInt64 = 4
    @inline(__always) func wish(_ i: Int, _ way: SIMD2<Float>, _ speed: Float) {
        let l = simd_length(way), w = l > 1e-4 ? way * (min(speed, 7.9) * 4096 / l) : .zero
        c.wish[i] = SIMD2(Int16(w.x), Int16(w.y))
    }

    /// What others see of a body's motion: how it moves, and which way it leans while it cannot.
    @inline(__always) func bearing(_ i: Int) -> SIMD2<Float> { Self.bearing(c, i) }
    @inline(__always) static func bearing(_ c: Columns, _ i: Int) -> SIMD2<Float> {
        c.velocity[i] * 0.7 + SIMD2(Float(c.wish[i].x), Float(c.wish[i].y)) * (0.3 / 4096)
    }

    /// Yaw eases toward a direction, the short way round.
    @inline(__always) func turn(_ i: Int, _ to: SIMD2<Float>, _ rate: Float) {
        // A cheap arctangent, good to a quarter of a degree; the pose has 256 steps.
        let ax = abs(to.x), ay = abs(to.y), t = min(ax, ay) / max(1e-6, max(ax, ay)), s = t * t
        var a = ((-0.0464964749 * s + 0.15931422) * s - 0.327622764) * s * t + t
        if ay > ax { a = .pi / 2 - a }; if to.x < 0 { a = .pi - a }; if to.y < 0 { a = -a }
        let aim = UInt16(truncatingIfNeeded: Int32(a * (32768 / .pi)))
        c.yaw[i] &+= UInt16(bitPattern: Int16(Float(Int16(bitPattern: aim &- c.yaw[i])) * rate))
    }

    /// A slow drift of its own, -1...1, smooth in time and different for everyone.
    @inline(__always) func drift(_ i: Int, _ g: UInt32) -> Float {
        let t = step &+ (UInt64(i) &* 37 & 63), k = t >> 6, f = Float(t & 63) * (1 / 64), s = f * f * (3 - 2 * f)
        let a = keyed.unit(i, g, k, .wander), b = keyed.unit(i, g, k + 1, .wander)
        return (a + (b - a) * s) * 2 - 1
    }

    /// The infected follow the scent of the living round corners, and noise.
    @inline(__always) func hunt(_ i: Int, _ p: SIMD2<Float>, _ z: Float, _ trait: Trait, _ vigour: Float) -> (SIMD2<Float>, Float) {
        let m = mood.at(p), g = c.generation[i]
        var way = SIMD2(m.dx.w, m.dy.w) / max(1e-20, m.value.w) + SIMD2(m.dx.y, m.dy.y) * 0.3
        var l = simd_length(way)
        // Scent seeps through thin walls. Far from prey, or held up at a wall, they take the way the living are thickest.
        let lost = m.value.w < 0.3 || l < 1e-3 || simd_length_squared(c.velocity[i]) < 0.04 && ground.clear[ground.cellOf(p)] < 300
        if lost, let prey, let h = self.way(p, z, prey), h != .zero { way = h; l = 1 }
        guard l > 1e-4 else { return (.zero, 0) }
        way /= l
        let sway = drift(i, g) * 0.8
        way = simd_normalize(way + SIMD2(-way.y, way.x) * sway)
        let keen = min(1, m.value.w * 0.5)
        return (way, (trait.pace + (trait.run - trait.pace) * keen) * (0.65 + 0.7 * vigour))
    }

    @inline(__always) func heading(_ i: Int, _ p: SIMD2<Float>, _ z: Float) -> SIMD2<Float>? {
        let k = Int(c.goal[i]); guard k < spotCount else { return nil }
        return way(p, z, spots[k].goal)
    }
    /// The way as a crowd takes it. Only someone pressed against a wall the way leads round needs the exact line.
    @inline(__always) func way(_ p: SIMD2<Float>, _ z: Float, _ goal: GoalID) -> SIMD2<Float>? {
        let h = paths.flow(from: [p.x, p.y, z], goal: goal, size: .person)
        if let h, h != .zero {
            let wall = ground.clearance(p, z)
            if wall.d < 0.35, simd_dot(h, wall.away) < -0.6 { return paths.heading(from: [p.x, p.y, z], goal: goal, size: .person) }
        }
        return h
    }

    /// The healthy: errands, pauses, and running when fear outgrows nerve.
    @inline(__always) func live(_ i: Int, _ lead: Int, _ p: SIMD2<Float>, _ z: Float, _ trait: Trait, _ vigour: Float, _ nerve: Float, _ ease: Float,
                                _ flags: inout Flags, _ posture: inout Posture) -> (SIMD2<Float>, Float) {
        if RoofView.isUp(c.goal[i]) {
            // The street under a low roof is not up here. Only a horde within reach of this floor.
            let up = dread.at(p, z, within: Dread.onTheRoof)
            if up.far < Dread.heard {
                // As far off as the roof goes: stand and wait. Before a horde they never give up.
                if !dread.isThere, isCornered(i, p, z, up.away) { flags.remove(.lingering); posture = .standing; return (.zero, 0) }
                flags.remove(.lingering); posture = .running
                return (alongEdge(p, z, up.away), trait.run * (0.72 + 0.5 * vigour))
            }
            return rooftop(i, p, z, ease, &flags, &posture)
        }
        let g = c.generation[i], terror = dread.at(p, z), calm = c.fear[i] == 0 && mood.here(p).x < 0.2
        let m = calm ? (value: .zero, dx: .zero, dy: .zero) : mood.at(p), felt = max(min(255, m.value.x * 45), Dread.fear(terror.far))
        var fear = Float(c.fear[i])
        fear = felt > fear ? fear + (felt - fear) * 0.7 + 1 : max(felt, fear - 3.6)
        c.fear[i] = UInt8(max(0, min(255, fear)))
        let limit = 45 + 90 * nerve, running = posture == .running
        if fear > (running ? limit * 0.55 : limit) {
            // Pick a refuge on breaking, and another one when fear has got there first.
            let k = Int(c.goal[i])
            let isNear = terror.far < Dread.faint
            func isSpoiled() -> Bool { k >= spotCount || (c.seat[i] == Seat.shelter ? !reaches(p, k) : isNear ? dread.at(SIMD2(spots[k].at.x, spots[k].at.y), spots[k].at.z).far < Dread.heard : spots[k].fear > m.value.x) || c.seat[i] == Seat.shelter && roofs.room[max(0, Int(spots[k].home))] <= 0 }
            if !running || (step &+ UInt64(i)) & 28 == 0 && isSpoiled() {
                // Every other one who can make it home does; the rest go up on the nearest roof.
                let refuge = isNear ? haven(i, p, z, terror.away) : (goal: refuges[Int(keyed.bits(i, g, step, .errand) % 4)], seat: Seat.none)
                if c.home[i] != Store.none, !isNear || dread.isThere, refuge.seat != Seat.homeward || keyed.bits(i, g, 0, .errand) & 1 == 0, let door = shelter(p, z, fear: m.value.x, isNear ? terror.away : .zero) { (c.goal[i], c.seat[i]) = (door, Seat.shelter) }
                else { (c.goal[i], c.seat[i]) = refuge }
            }
            if c.seat[i] == Seat.shelter, case let door = spots[Int(c.goal[i])].at, simd_distance_squared(SIMD2(door.x, door.y), p) < 2.2, abs(z - door.z) < 1 {
                c.seat[i] = Seat.atShelter; flags.remove(.lingering); posture = .running; return (.zero, 0) }
            flags.remove(.lingering); posture = .running
            // Home: in, and the door shut.
            if c.seat[i] == Seat.homeward, case let at = spots[Int(c.goal[i])].at, simd_length_squared(SIMD2(at.x, at.y) - p) < 2.2, abs(z - at.z) < 1 {
                c.goal[i] = Store.none; c.seat[i] = Seat.atDoor; posture = .standing; return (.zero, 0)
            }
            if terror.far < Dread.faint { return (flight(i, p, z, terror.far, terror.away), trait.run * (0.72 + 0.5 * vigour)) }
            var away = SIMD2(-m.dx.x, -m.dy.x); let l = simd_length(away); away = l > 1e-6 ? away / l : .zero
            let near = min(1, m.value.x * 0.25), h = heading(i, p, z) ?? .zero
            var way = away * (0.25 + 0.9 * near) + h * (1.1 - 0.5 * near); let w = simd_length(way)
            if w < 0.05 { way = h } else { way /= w }
            return (way, trait.run * (0.72 + 0.5 * vigour))
        }
        if running { posture = .walking; flags.insert(.lingering); c.timer[i] = UInt16(5 + keyed.bits(i, g, step, .linger) % 22) }
        let resident = c.home[i] != Store.none
        if flags.contains(.lingering) || Int(c.goal[i]) >= spotCount {
            if c.timer[i] > 0 {
                // Nobody lingers in a crush: it wears out the pause, and they move on.
                c.timer[i] -= min(c.timer[i], press(p) > 4 ? 12 : 1); posture = ease > 0.8 ? .seated : .standing
                guard Int(c.goal[i]) < spotCount, c.seat[i] <= Seat.last, spots[Int(c.goal[i])].cells > 0 else { return (.zero, 0) }
                let to = seat(i, Int(c.goal[i]), c.seat[i]) - p, l = simd_length(to)
                if l > 0.45, l < 4 { posture = .walking; return (to / l, min(0.7, l)) }
                return (.zero, 0)
            }
            flags.remove(.lingering); c.timer[i] = 0
            // The city's own ask where to go next, and `assign` answers at the end of the step; visitors please themselves.
            if resident { ask(i); posture = .standing; return (.zero, 0) }
            wander(i, p, g)
            guard Int(c.goal[i]) < spotCount else { posture = .standing; return (.zero, 0) }        // There is nowhere to go.
        }
        // Patience: whoever has stood in a jam for too long thinks of somewhere else to go.
        // The same count makes them turn sideways, long before.
        if simd_length_squared(c.velocity[i]) < 0.04 { c.timer[i] &+= 1
            if c.timer[i] > 60 + UInt16(120 * nerve) { c.timer[i] = 0; if resident { ask(i); posture = .standing; return (.zero, 0) }; wander(i, p, g) }
        } else if c.timer[i] > 0 { c.timer[i] -= 1 }
        posture = .walking
        let k = Int(c.goal[i]), s = spots[k], d = SIMD2(s.at.x, s.at.y) - p, chair = c.seat[i]; var direct: SIMD2<Float>?
        if chair == Seat.homeward {
            if simd_length_squared(d) < 2.2, abs(z - s.at.z) < 1 { c.goal[i] = Store.none; c.seat[i] = Seat.atDoor; posture = .standing; return (.zero, 0) }
        } else if chair <= Seat.last, s.cells > 0 {
            let q = seat(i, k, chair), to = q - p, l = simd_length(to)
            if l < 0.45 || (l < 2 && c.timer[i] > 4) { flags.insert(.lingering); c.timer[i] = pause(i, g); return (.zero, 0) }
            // Straight across once it is in sight.
            if l < 20, open(p, z, to: q) { direct = to / l }
            // In the middle of the place and no way through to the seat: here will do.
            else if simd_length_squared(d) < 2.2, abs(z - s.at.z) < 1 { flags.insert(.lingering); c.timer[i] = pause(i, g); return (.zero, 0) }
        } else {
            let close = 1 + 22 * ease * ease
            if simd_length_squared(d) < close * close, abs(z - s.at.z) < 1 { flags.insert(.lingering); c.timer[i] = pause(i, g); return (.zero, 0) }
        }
        guard let h = direct ?? heading(i, p, z) else {       // No way there: think of another place, though not on every turn.
            if (step &+ UInt64(i)) & 60 == 0 { if resident { ask(i) } else { wander(i, p, g) } }
            return (.zero, 0)
        }
        if h == .zero { return (.zero, 0) }         // The way is still being worked out.
        // Word of people coming the other way makes everyone keep right well before they meet, and leaves room at a street's mouth.
        let s4 = streams.here(p)
        let ours = max(0, h.x) * s4.x + max(0, -h.x) * s4.y + max(0, h.y) * s4.z + max(0, -h.y) * s4.w
        let theirs = max(0, -h.x) * s4.x + max(0, h.x) * s4.y + max(0, -h.y) * s4.z + max(0, h.y) * s4.w
        let right = 0.75 * theirs / (ours + theirs + 1)
        let sway = drift(i, g) * 0.22 - right
        var way = h + SIMD2(-h.y, h.x) * sway, pace = trait.pace * (0.65 + 0.75 * vigour)
        // Those who walk together keep together: catch up, or wait.
        if lead != i, c.goal[lead] == c.goal[i], !c.flags[lead].contains(.lingering) {
            let to = c.place[lead] - p, l = simd_length(to)
            if l > 0.45, l < 8 { way += to / l * 0.6; pace *= simd_dot(to, h) > 0 ? 1.35 : 0.7 }
        }
        return (dread.perils.map { $0.round(p, z, way) } ?? way, pace)
    }

    /// The thickest crowd an arm's length away, on any side.
    @inline(__always) func press(_ p: SIMD2<Float>) -> Float {
        max(max(density.glance(p + SIMD2(1.1, 0)).x, density.glance(p - SIMD2(1.1, 0)).x), max(density.glance(p + SIMD2(0, 1.1)).x, density.glance(p - SIMD2(0, 1.1)).x))
    }

    @inline(__always) func ask(_ i: Int) { c.goal[i] = Store.none; c.seat[i] = Seat.none }
    @inline(__always) func pause(_ i: Int, _ g: UInt32) -> UInt16 { UInt16(8 + keyed.bits(i, g, step, .linger) % 700) }
    /// Rows come in fours, and some fours are twos and threes who walk together. Leader and followers share a chunk of work, so
    /// a follower may read its leader.
    @inline(__always) func leader(_ i: Int) -> Int {
        let l = i & ~3
        guard l != i, c.home[l] == c.home[i], c.home[i] != Store.none, c.flags[l].contains(.alive), c.kind[l] == .civilian else { return i }
        return UInt64(i & 3) <= keyed.bits(l, c.generation[l], 0, .side) % 4 ? l : i
    }
    /// The nearest place one can walk to from here. The nearest of all may lie on the next island.
    func nearestSpot(_ i: Int) -> Int {
        let p = c.place[i], z = c.height[i]; var from = 0, nearest = Float.infinity
        for k in 0..<spotCount { let rise = (spots[k].at.z - z) * 4, d = simd_distance_squared(SIMD2(spots[k].at.x, spots[k].at.y), p) + rise * rise
            if d < nearest, way(p, z, spots[k].goal) != nil { nearest = d; from = k } }
        return from
    }

    /// Five places drawn and the easiest to get to taken, now and then a far one. Queues on the way count as distance.
    func wander(_ i: Int, _ p: SIMD2<Float>, _ g: UInt32) {
        guard spotCount > 0 else { return }
        let from = nearestSpot(i)
        let r = keyed.bits(i, g, step, .errand), row = travel + from * CrowdWorld.spotLimit
        @inline(__always) func pick(_ b: UInt64) -> Int { Int(Float(b & 0xFFF) * (1 / 4096) * Float(spotCount)) }
        var best = pick(r)
        if r >> 60 != 0 { for k in 1..<5 { let j = pick(r >> UInt64(12 * k)); if j != from, best == from || row[j] < row[best] { best = j } } }
        c.goal[i] = UInt16(best != from && row[best] >= CrowdWorld.noWay ? from : best)
    }

    /// From bite to turning, about nine seconds. The body keeps its row, its id and its looks.
    @inline(__always) func sicken(_ i: Int, _ posture: Posture) -> Posture {
        if step & 1 == 0 { c.infection[i] += 1 }
        switch c.infection[i] {
        case 255:
            c.kind[i] = keyed.unit(i, c.generation[i], 0, .turn) < 0.12 ? .runner : .zombie
            c.flags[i].remove(.lingering | .holding | .fighting); c.timer[i] = 12; return .rising
        case 90...: return .down
        default: return posture
        }
    }
}

/// The simulation: one table of bodies, stepped in a fixed order of phases.
///
///     edits -> paths -> input -> grid -> density -> moods -> fight -> touch -> move -> falling -> events
///
/// Phases that run on several threads are cut into the same pieces for any thread count, and each piece writes only its own.
public final class CrowdWorld: Simulation {
    /// `ground`: edits taken in by the footing; `homes`: residents and lost places; `paths`: the surface and its fields.
    public struct Phases { public var ground = 0.0, homes = 0.0, assign = 0.0, stroll = 0.0, cells = 0, paths = 0.0, grid = 0.0, density = 0.0, moods = 0.0, fight = 0.0, life = 0.0, touch = 0.0, move = 0.0, poses = 0.0 }
    /// Milliseconds spent by phase in the last step; filled only when `timed`.
    public private(set) var phases = Phases()
    public var timed = false
    /// Milliseconds the opening took: walking the ground, surveying the surface, joining it up.
    public let opening: (ground: Double, surface: Double, portals: Double)
    /// The ground came from a survey instead of from the solids.
    public let recalled: Bool
    let streetPoints: [SIMD3<Float>], bounds: SIMD2<Float>
    var isTakingInGround: Bool { !waiting.isEmpty }
    var isTakingIn: Bool { !waiting.isEmpty || solids.revision != seenRevision || paths.surface.isBehind(solids) }
    private static func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1e3 + Double(d.components.attoseconds) * 1e-15 }

    let store: Store, solids: any Solids, footing: Footing, workers: Workers
    let keyed: Keyed
    let grid: SpatialGrid, density: DensityField, mood: MoodField, paths: Fields, traits: UnsafeMutablePointer<Trait>, life: Life, sides: Sides, roofs: Roofs, windows = Windows(), movers: Movers, perils = Perils(), folk: Folk
    private let streams: MoodField, impulses: UnsafeMutablePointer<Impulse>
    let spots: UnsafeMutablePointer<Spot>
    private let poses: UnsafeMutablePointer<CrowdPose>
    /// Between places, by `spotLimit`; the free nodes of each place; rows with nothing to do.
    let travel: UnsafeMutablePointer<Float>, cells, asking: UnsafeMutablePointer<Int32>
    /// A machine's people as last counted: in the building, on their way in; who came out last, who is next, who is first.
    struct Staff { var residents = 0, atWork = 0, door = -1, inside = 0, coming = 0, turn = -1, next = -1, first = -1, again: UInt64 = 0 }
    var staff: [Staff] = []
    /// Doors come first in `spots`, resting places from here on.
    var firstPlace = 0
    private(set) var spotCount = 0
    private var impulseCount = 0, refuges = SIMD4<UInt16>.zero
    private(set) var stepCount: UInt64 = 0
    private var waiting: [(low: SIMD3<Float>, high: SIMD3<Float>)] = []
    private var seenRevision: UInt64
    var posed = false
    private(set) var truth = Truth()
    var settled = false, groundMoved = false, moving: Opening?
    private var sieges: [Siege] = []
    /// Whom somebody outside the city holds up.
    var hand: Hand?
    /// An outbreak still pouring out of its source.
    private struct Siege { var at: SIMD3<Float>, left: Int }

    public internal(set) var events: [SimEvent] = []
    public var details: [BodyDetail] { life.details(store, in: focus) }
    public var focus: (low: SIMD2<Float>, high: SIMD2<Float>)? { didSet { posed = false } }

    static let spotLimit = 96, doorLimit = 56, walk: Float = .infinity, homes = 4096, noWay: Float = 100_000, nowhere: Float = -1000, impulseLimit = 32, chunk = 256, pathWork = 30_000, editLimit = 8, editSide: Float = 8, editArea: Float = 100

    /// `streets` are points known to be on the ground: everywhere reachable from them is walkable. `survey` comes from an earlier
    /// world with the same bounds and streets; only `changed` is then asked again. One that does not fit is ignored.
    public init(solids: any Solids, low: SIMD2<Float>, high: SIMD2<Float>, streets: [SIMD3<Float>], seed: UInt64, capacity: Int = 24_000, threads: Int = 1,
                survey: Data? = nil, changed: [(low: SIMD3<Float>, high: SIMD3<Float>)] = []) {
        life = Life(capacity: capacity, low: low, high: high, revision: solids.revision); movers = Movers(low: low, high: high); sides = Sides(capacity: capacity); folk = Folk(capacity: capacity)
        self.solids = solids; keyed = Keyed(seed: seed); store = Store(capacity: capacity); workers = Workers(count: threads)
        let clock = ContinuousClock(), start = clock.now
        func blank() -> Surface { Surface(low: [low.x, low.y, -4], high: [high.x, high.y, max(40, 40 + (streets.map(\.z).max() ?? 0))], deep: streets.filter { $0.z < -0.5 }) }
        let known = survey.flatMap { Self.recall($0, low: low, high: high, streets: streets, surface: blank) }
        roofs = known?.2 ?? Roofs(); for r in changed { roofs.forget(low: r.low, high: r.high) }
        streetPoints = streets; bounds = high; recalled = known != nil
        footing = known?.0 ?? Footing(low: low, high: high); seenRevision = solids.revision
        if known == nil { footing.bake(solids, from: streets) } else {
            for r in changed { footing.rebake(solids, low: [r.low.x, r.low.y], high: [r.high.x, r.high.y]) }
            // An island that moved touches nothing the walk could go on from, so it starts again from every known point.
            if !changed.isEmpty { _ = footing.extend(solids, from: streets) }
        }
        let grounded = clock.now
        grid = SpatialGrid(low: low, high: high, capacity: capacity); density = DensityField(footing, capacity: capacity); mood = MoodField(footing); streams = MoodField(footing, MoodField.streams)
        let surface = known?.1 ?? blank()
        if streets.isEmpty { } else if known == nil { surface.rebuildAll(solids) } else { surface.resume(solids, changed) }
        let surfaced = clock.now
        paths = Fields(surface: surface)
        opening = (Self.ms(grounded - start), Self.ms(surfaced - grounded), Self.ms(clock.now - surfaced))
        traits = .allocate(capacity: 256); for k in 0..<256 { (traits + k).initialize(to: BodyKind(rawValue: UInt8(k)).map(Trait.of) ?? Trait()) }
        impulses = .allocate(capacity: Self.impulseLimit); spots = .allocate(capacity: Self.spotLimit); poses = .allocate(capacity: capacity)
        travel = .allocate(capacity: Self.spotLimit * Self.spotLimit); travel.initialize(repeating: 0, count: Self.spotLimit * Self.spotLimit)
        cells = .allocate(capacity: Self.spotLimit * Frame.mostCells); cells.initialize(repeating: 0, count: Self.spotLimit * Frame.mostCells)
        asking = .allocate(capacity: capacity); asking.initialize(repeating: 0, count: capacity)
        spots.initialize(repeating: Spot(goal: GoalID(raw: 0), at: .zero), count: Self.spotLimit)
        poses.initialize(repeating: CrowdPose(x: 0, y: 0, z: 0, yaw: 0, phase: 0, kind: .civilian, posture: .dead, look: 0, health: 0, generation: 0), count: capacity)
        events.reserveCapacity(256); sieges.reserveCapacity(8)
    }
    deinit { traits.deallocate(); impulses.deallocate(); spots.deallocate(); poses.deallocate(); travel.deallocate(); cells.deallocate(); asking.deallocate() }

    /// Bytes of simulation state, all fields included.
    public var bytes: Int { store.bytes + grid.bytes + footing.bytes + density.bytes + mood.bytes + streams.bytes + paths.bytes + life.bytes + sides.bytes + roofs.bytes + windows.bytes + movers.bytes + folk.bytes + store.capacity * 16 }
    public var population: Int { store.live }
    public var freePlaces: Int { store.capacity - store.live }
    public var pathsBuilding: Bool { !paths.isSettled }

    // MARK: Step

    /// Events of steps nobody was shown, before those of the last one; or none, for a moment in which nothing happened.
    func recount(_ before: [SimEvent]?) { if let before { events.insert(contentsOf: before.prefix(4000), at: 0) } else { events.removeAll(keepingCapacity: true) }; posed = false }

    public func step(_ input: SimInput) {
        events.removeAll(keepingCapacity: true); posed = false
        let clock = ContinuousClock(); var last = clock.now
        @inline(__always) func lap(_ slot: WritableKeyPath<Phases, Double>) {
            guard timed else { return }
            let now = clock.now, d = now - last; last = now
            phases[keyPath: slot] = Self.ms(d)
        }
        if isWild { seenRevision = solids.revision } else if solids.revision != seenRevision {
            // In pieces, so that a house coming down does not have to be walked around in a single step.
            for r in solids.dirty(since: seenRevision) {
                let size = r.high - r.low, nx = max(1, Int((size.x / Self.editSide).rounded(.up))), ny = max(1, Int((size.y / Self.editSide).rounded(.up)))
                for y in 0..<ny { for x in 0..<nx {
                    let a = SIMD2(Float(x) / Float(nx), Float(y) / Float(ny)), b = SIMD2(Float(x + 1) / Float(nx), Float(y + 1) / Float(ny))
                    waiting.append((r.low + size * SIMD3(a, 0), r.low + size * SIMD3(b, 1))) } }
            }
            seenRevision = solids.revision
        }
        if !waiting.isEmpty {
            // A collapse is taken in over several steps, first come first served.
            var taken = 0, area: Float = 0
            while taken < min(waiting.count, Self.editLimit), area < Self.editArea {
                let r = waiting[taken]; taken += 1; area += (r.high.x - r.low.x) * (r.high.y - r.low.y)
                let a = SIMD2(r.low.x, r.low.y), b = SIMD2(r.high.x, r.high.y)
                // Opening a wall may let new ground behind it be reached, so the region that changed can be larger than the edit.
                let grown = footing.rebake(solids, low: a, high: b)
                mood.survey(footing, low: grown.low, high: grown.high); streams.survey(footing, low: grown.low, high: grown.high)
            }
            waiting.removeFirst(taken); groundMoved = true
        }
        lap(\.ground)
        if !isWild { paths.refresh(solids, work: Self.pathWork) }
        lap(\.paths); if timed { phases.cells = paths.surface.sampledCells }
        take(input)
        life.carry(frame, self, hand)
        movers.advance()
        lap(\.homes)
        grid.build(store.columns, rows: store.rows)
        lap(\.grid)
        splat()
        lap(\.density)
        if stepCount % 3 == 0 { mood.spread(workers); streams.spread(workers); if stepCount % 15 == 0 { judgePlaces() } }
        lap(\.moods)
        life.before(self)
        if folk.isOn { folk.step(self) }
        lap(\.fight)
        let f = frame, n = (f.rows + Self.chunk - 1) / Self.chunk
        // On an island most rows already moved in Folk. Don't wake a helper just to skip them.
        let serial = isWild && f.rows <= 2048
        if serial { for i in 0..<f.rows { f.touch(i) } }
        else { workers.run(n) { k in for i in k * Self.chunk..<min(f.rows, (k + 1) * Self.chunk) { f.touch(i) } } }
        lap(\.touch)
        if serial { for i in 0..<f.rows { f.move(i) } }
        else { workers.run(n) { k in for i in k * Self.chunk..<min(f.rows, (k + 1) * Self.chunk) { f.move(i) } } }
        lap(\.move)
        life.after(self)
        lap(\.life)
        assign()
        lap(\.assign)
        for k in 0..<4 { stroll(Int(stepCount) * 4 + k) }
        lap(\.stroll)
        if truth.rain + truth.snow > 0 { life.rinse(f) }
        impulseCount = 0; stepCount += 1
    }

    /// Walk one pair of places in the mind, along the way people would take, and note how long it is and how crowded.
    /// All pairs come round every few seconds, so errands bend around jams and broken roads.
    private func stroll(_ turn: Int) {
        guard spotCount > 1 else { return }
        let a = turn / spotCount % spotCount, b = turn % spotCount, v = footing.view, d = density.view, f = frame
        guard a != b else { return }
        var p = SIMD2(spots[a].at.x, spots[a].at.y), z = spots[a].at.z, cost: Float = 0
        let end = SIMD2(spots[b].at.x, spots[b].at.y)
        for _ in 0..<400 {
            if simd_distance_squared(p, end) < 4 { break }
            guard let h = f.way(p, z, spots[b].goal) else { cost = Self.noWay; break }
            if h == .zero { cost += simd_distance(p, end) + 20; break }
            p += h; let n = v.node(v.cellOf(p), z); if n >= 0 { z = Float(v.z[n]) }
            let press = max(0, d.glance(p).x - 2.5); cost += 1 + 0.4 * press * press
        }
        travel[a * Self.spotLimit + b] = cost
    }

    var frame: Frame {
        Frame(c: store.columns, rows: store.rows, step: stepCount, keyed: keyed, ground: footing.view, grid: grid.view, density: density.view,
              mood: mood.view, streams: streams.view, traits: traits, impulses: impulses, impulseCount: impulseCount, paths: paths, solids: solids, roofs: roofs.view, spots: spots, spotCount: spotCount, refuges: refuges, travel: travel, cells: cells, cellOfNode: footing.cells, prey: life.prey, dread: dread, movers: movers.view, dark: min(1, max(0, truth.night)), wet: min(1, max(0, truth.rain + truth.snow)), minds: life.minds, own: folk.own)
    }

    /// The horde, and what the app shows falling or burning.
    var dread: Dread { var d = life.map.dread; if perils.count > 0 { d.perils = perils.view }; return d }

    /// Lay every body into the density lattice, in strips: first the even ones, then the odd ones, so neighbours never write together.
    private func splat() {
        density.slide(footing, keyed.unit(0, 0, stepCount, .side), keyed.unit(1, 0, stepCount, .side))
        let d = density.view, g = grid.view, c = store.columns, traits = traits, mood = mood, given = mood.given, coming = streams.given
        let binsPerStrip = DensityField.strip / 2, strips = (g.depth + binsPerStrip - 1) / binsPerStrip
        let feeding = stepCount % 3 == 0 && mood.hasStreets
        let count = Int(g.starts[g.depth * g.width])
        let centres = density.clear(count: count, shadows: !life.giants.isEmpty || movers.count > 0)
        func lay(_ s: Int) {
            for k in Int(g.starts[s * binsPerStrip * g.width])..<Int(g.starts[min(g.depth, (s + 1) * binsPerStrip) * g.width]) {
                let i = Int(g.order[k]), flags = c.flags[i]
                centres?[k] = -1
                if !flags.isDisjoint(with: .airborne | .limp) { continue }
                let p = c.place[i], v = Frame.bearing(c, i), t = traits[Int(c.kind[i].rawValue)]
                if t.mass > 100 { continue }
                // Whoever is up on others presses on nobody beside them.
                if c.gait[i].raise < 0.3 {
                    let centre = d.add(p, SIMD4(1, v.x, v.y, t.infected ? 1 : 0))
                    centres?[k] = Int32(centre)
                }
                if feeding {
                    let m = mood.cellOf(p), w = SIMD2(Float(c.wish[i].x), Float(c.wish[i].y)) * (1 / 4096)
                    coming[m] += SIMD4(max(0, w.x), max(0, -w.x), max(0, w.y), max(0, -w.y))
                    if t.infected { given[m] += SIMD4(0.9, 0, 1, 0) } else {
                        let scared = c.posture[i] == .running ? Float(c.fear[i]) * (0.11 / 255) : 0
                        given[m] += SIMD4(scared, scared, 0, 1)
                    }
                }
            }
        }
        if count <= 2048 {
            for s in stride(from: 0, to: strips, by: 2) { lay(s) }
            for s in stride(from: 1, to: strips, by: 2) { lay(s) }
        } else {
            workers.run((strips + 1) / 2) { lay($0 * 2) }
            workers.run(strips / 2) { lay($0 * 2 + 1) }
        }
        life.shadow(d, c)
        if movers.count > 0 { movers.shadow(d, footing.view) }
    }

    /// How frightening each place is, and the four calmest as refuges.
    private func judgePlaces() {
        guard spotCount > 0 else { return }
        let m = mood.view
        for k in 0..<spotCount { let v = m.at([spots[k].at.x, spots[k].at.y]).value; spots[k].fear = v.x + v.z; spots[k].crowd = v.w }
        var best = SIMD4<UInt16>(repeating: 0), worth = SIMD4<Float>(repeating: .infinity)
        for k in 0..<spotCount {
            for r in 0..<4 where spots[k].fear < worth[r] {
                for q in stride(from: 3, to: r, by: -1) { worth[q] = worth[q - 1]; best[q] = best[q - 1] }
                worth[r] = spots[k].fear; best[r] = UInt16(k); break
            }
        }
        for r in 0..<4 where worth[r] == .infinity { best[r] = best[0] }
        refuges = best
    }

    // MARK: Input

    private func take(_ input: SimInput) {
        if !settled || input.truth.machines != truth.machines || groundMoved { house(input.truth.machines) }
        truth = input.truth
        for cue in input.cues { play(cue) }
        sides.tend(self, truth)
        for k in sieges.indices {
            // They come up only where there is room, so a source pours as fast as its streets drain.
            for _ in 0..<min(40, sieges[k].left) where spawn(keyed.unit(sieges[k].left, 0, stepCount, .turn) < 0.12 ? .runner : .zombie, near: sieges[k].at, spread: 12, room: 5.5) != nil {
                sieges[k].left -= 1
            }
        }
        sieges.removeAll { $0.left <= 0 }
    }

    func addSpot(_ p: SIMD3<Float>, reach: Float = .infinity) {
        guard spotCount < Self.spotLimit else { return }
        for k in 0..<spotCount { let d = simd_distance(spots[k].at, p); travel[k * Self.spotLimit + spotCount] = d; travel[spotCount * Self.spotLimit + k] = d }
        // `fill` may have been here before.
        spots[spotCount].goal = paths.goal([p], crowded: false, measured: false, reach: reach); spots[spotCount].at = p; paths.prepare(spots[spotCount].goal, .person); spotCount += 1
    }

    func survey(low: SIMD2<Float>, high: SIMD2<Float>) { mood.survey(footing, low: low, high: high); streams.survey(footing, low: low, high: high) }

    private func play(_ cue: Cue) {
        switch cue {
        case let .outbreak(at, count): sieges.append(Siege(at: at, left: count))
        case let .kaiju(target):
            let door = Int(target) < staff.count ? max(0, staff[Int(target)].door) : 0
            if spotCount > 0 { life.awaken(self, .kaiju, near: spots[door].at) }
        case let .fire(at), let .crash(at), let .saucer(at):
            let m = mood.cellOf([at.x, at.y]); mood.given[m] += SIMD4(30, 40, 0, 0); events.append(.strike(at: at, force: 1))
        case let .soldiers(at, facing, count):
            let front = simd_length(facing) > 1e-3 ? simd_normalize(facing) : SIMD2(1, 0), side = SIMD2(-front.y, front.x), across = max(1, Int(Float(count * 4).squareRoot()))
            for k in 0..<count {
                let q = SIMD2(at.x, at.y) + side * (Float(k % across) - Float(across - 1) / 2) * 0.62 - front * Float(k / across) * 0.75
                guard let id = spawn(k % 9 == 4 ? .heavy : .rifle, near: [q.x, q.y, at.z], spread: 0.3) else { continue }
                store.columns.yaw[Int(id.index)] = UInt16(truncatingIfNeeded: Int(atan2(front.y, front.x) * (32768 / .pi)))
            }
        case let .heal(at, reach): life.heal(frame, self, at: [at.x, at.y], reach: reach)
        case .calm:
            windows.release(frame, self); movers.release(frame, self); life.calm(frame, self); windows.mend(self)
            sieges.removeAll(keepingCapacity: true)
            let c = store.columns
            // The dream ends: visitors vanish, the city's own people are themselves again.
            for i in 0..<store.rows where c.flags[i].contains(.alive) && !folk.isOwn(i, c) {
                if c.home[i] == Store.none { remove(store.id(i)); continue }
                c.kind[i] = .civilian; c.infection[i] = 0; c.fear[i] = 0; c.flags[i].remove(.fighting)
            }
        }
    }

    public func remove(_ id: BodyID) { if store.contains(id) { store.remove(id); note(.gone(id)) } }
    /// Pictures and sounds may be dropped in a busy step; damage never is.
    func note(_ e: SimEvent) { switch e { case .edit, .pane: events.append(e); default: if events.count < (folk.isOn ? 4000 : 200) { events.append(e) } } }
    /// Something frightening or loud happened here.
    func alarm(at p: SIMD2<Float>, fear: Float, noise: Float) { mood.given[mood.cellOf(p)] += SIMD4(fear, noise, 0, 0) }

    /// A body on free ground about `at`. Tries a widening disc.
    @discardableResult func spawn(_ kind: BodyKind, near at: SIMD3<Float>, spread: Float, room: Float = .infinity, again: Int = 0) -> BodyID? {
        let v = footing.view, clear: Int16 = kind == .kaiju || kind == .golem ? 390 : 90
        for t in 0..<(room < .infinity ? 6 : 64) {
            let r = keyed.bits(store.rows &+ store.live << 20, UInt32(t &+ again &* 64), stepCount, .place), a = Keyed.unit(r) * 2 * .pi, far = Keyed.unit(r << 24).squareRoot() * spread * (1 + Float(t) / 16)
            let p = SIMD2(at.x, at.y) + SIMD2(sin(a), cos(a)) * far, n = v.node(v.cellOf(p), at.z)
            if n >= 0, v.clear[n] >= clear, v.clearance(p, Float(v.z[n])).d >= Frame.room, room == .infinity || density.view.glance(p).x < room, movers.view.out(p, Float(v.z[n]), traits[Int(kind.rawValue)].radius, v) == nil { return dress(store.spawn(kind, at: p, height: Float(v.z[n]))) }
        }
        return nil
    }

    func dress(_ id: BodyID?) -> BodyID? {
        guard let id else { return nil }
        let i = Int(id.index), r = keyed.bits(i, id.generation, 0, .look)
        store.columns.look[i] = UInt16(truncatingIfNeeded: r); store.columns.yaw[i] = UInt16(truncatingIfNeeded: r >> 16); store.columns.stride[i] = UInt16(truncatingIfNeeded: r >> 32)
        if events.count < 200 { events.append(.born(id)) }
        return id
    }

    // MARK: Giants

    /// Push everyone within `radius`. Takes effect in the coming step's move phase.
    func impulse(at p: SIMD3<Float>, radius: Float, strength: Float) {
        guard impulseCount < Self.impulseLimit else { return }
        (impulses + impulseCount).initialize(to: Impulse(center: [p.x, p.y], radius: radius, strength: strength, height: p.z)); impulseCount += 1
        mood.given[mood.cellOf([p.x, p.y])] += SIMD4(300, 80, 0, 0)
    }

    // MARK: Output

    var infected: Int { let c = store.columns; return (0..<store.rows).reduce(0) { $0 + (c.flags[$1].contains(.alive) && traits[Int(c.kind[$1].rawValue)].infected ? 1 : 0) } }
    func crowding(_ p: SIMD2<Float>) -> Float { density.view.glance(p).x }
    /// Distance to every body within `r` of a row's body. For checks and pictures.
    func neighbours(of i: Int, within r: Float, _ visit: (Float) -> Void) {
        let c = store.columns, p = c.place[i]
        grid.view.near(p, r) { j in if j != i { let d = simd_distance(p, c.place[j]); if d < r { visit(d) } }; return true }
    }

    public func withCrowd<R>(_ body: (UnsafeBufferPointer<CrowdPose>) -> R) -> R {
        if !posed {
            let out = poses
            present { i, b in out[i] = CrowdPose(x: b.x, y: b.y, z: b.z, yaw: b.yaw, phase: b.phase, kind: BodyKind(rawValue: b.kind)!, posture: Posture(rawValue: b.posture)!,
                                                 look: b.look, health: b.health, generation: b.generation, reserved: b.flags) } empty: { out[$0].generation = 0 }
            posed = true
        }
        return body(UnsafeBufferPointer(start: poses, count: store.rows))
    }

    /// Deck occupants stay hidden from simulation. Only their existing render rows move.
    private var deck: [(BodyID, SIMD3<Float>, UInt8)] = []
    public func clearDeck() { deck.removeAll(keepingCapacity: true) }
    public func aboard(_ id: BodyID, at p: SIMD3<Float>, yaw: UInt8) { deck.append((id, p, yaw)) }

    public func writeCrowd(into buffer: UnsafeMutableBufferPointer<CrowdBody>) -> Int {
        guard store.rows > 0 else { return 0 }
        precondition(buffer.count >= store.rows, "the crowd needs room for \(store.rows) rows, not \(buffer.count)")
        let out = buffer.baseAddress!
        present { out[$0] = $1 } empty: { out[$0].generation = 0 }
        if !deck.isEmpty, folk.isOn {
            let c = store.columns
            func fixed(_ v: Float) -> Int16 { Int16(clamping: Int((v * 64).rounded())) }
            for (id, p, yaw) in deck where store.contains(id) {
                let i = Int(id.index)
                guard folk.isKnown(i, c), folk.errants[i].isHidden, c.health[i] > 0 else { continue }
                var body = CrowdBody(x: fixed(p.x), y: fixed(p.y), z: fixed(p.z), yaw: yaw, kind: c.kind[i].rawValue,
                                     posture: Posture.standing.rawValue, look: c.look[i], health: c.health[i],
                                     generation: UInt8(truncatingIfNeeded: id.generation), flags: life.minds[i].marks & Mind.shown)
                folk.present(&body, i, c)
                out[i] = body
            }
        }
        return store.rows
    }

    /// Whoever holds on to a car (riders, and those at its windows) is drawn where the car is drawn: `drawn` is where each car's middle stands in the picture, which can be a tell ahead of the car the simulation has.
    public func hold(_ rows: UnsafeMutableBufferPointer<CrowdBody>, _ n: Int, _ drawn: [InstanceID: SIMD3<Float>]) {
        guard !drawn.isEmpty, n > 0 else { return }
        let f = frame, c = f.c, bodies = movers.bodies
        func put(_ i: Int, _ k: Int) {
            guard i >= 0, i < n, i < f.rows, rows[i].generation == UInt8(truncatingIfNeeded: c.generation[i]) else { return }
            let b = bodies[k]; guard let to = drawn[b.id] else { return }
            let d = to - b.at; guard simd_length(d) > 0.001 else { return }
            let p = c.place[i] + SIMD2(d.x, d.y), z = c.height[i] + d.z
            @inline(__always) func fixed(_ v: Float) -> Int16 { Int16(truncatingIfNeeded: Int32(max(-32768, min(32767, (v * 64).rounded())))) }
            rows[i].x = fixed(p.x); rows[i].y = fixed(p.y); rows[i].z = fixed(z) }
        for k in 0..<movers.count { let b = bodies[k]; guard b.isCar else { continue }
            for r in [b.riders.0, b.riders.1] where r.row >= 0 && c.generation[Int(r.row)] == r.generation { put(Int(r.row), k) } }
        for k in 0..<Windows.most { let s = windows.slots[k]; guard s.car != 0, s.isBusy, let m = movers.index(s.car) else { continue }
            for r in [s.lead, s.victim] where r.index >= 0 && c.generation[Int(r.index)] == r.generation { put(Int(r.index), m) } }
    }

    /// Every row as it should be drawn, in chunks over the threads.
    @inline(__always) private func present(_ put: (Int, CrowdBody) -> Void, empty: (Int) -> Void) {
        let clock = ContinuousClock(), start = clock.now
        let f = frame, c = f.c, focus = focus, minds = life.minds, n = (f.rows + Self.chunk - 1) / Self.chunk
        workers.run(n) { k in for i in k * Self.chunk..<min(f.rows, (k + 1) * Self.chunk) {
            guard c.flags[i].contains(.alive), c.posture[i] != .working else { empty(i); continue }
            var p = c.place[i]
            if let focus {      // Fades in over three units, so nobody jumps as the window passes.
                let inside = min((p - focus.low).min(), (focus.high - p).min())
                if inside > 0 { p += f.spread(i) * min(1, inside / 3)
                    if f.movers.count > 0, c.flags[i].isDisjoint(with: .limp | .airborne | .stray), let q = f.movers.out(p, c.height[i], f.traits[Int(c.kind[i].rawValue)].radius, f.ground) { p = q } }
            }
            @inline(__always) func fixed(_ v: Float) -> Int16 { Int16(truncatingIfNeeded: Int32(max(-32768, min(32767, v * 64)))) }
            var body = CrowdBody(x: fixed(p.x), y: fixed(p.y), z: fixed(c.height[i]), yaw: UInt8(c.yaw[i] >> 8), phase: UInt8(c.stride[i] >> 8), kind: c.kind[i].rawValue,
                                 posture: c.posture[i].rawValue, look: c.look[i], health: c.health[i], generation: UInt8(truncatingIfNeeded: c.generation[i]), flags: minds[i].generation == c.generation[i] ? minds[i].marks & Mind.shown : 0)
            if f.isOwn(i) { folk.present(&body, i, c) } else if c.kind[i] == .limb {
                body.spare = c.infection[i]
                if folk.isOn, folk.isKnown(i, c) { folk.present(&body, i, c) }
                if folk.isOn && folk.gore == 0 { body.flags = 0 }
            }
            let g = c.gait[i], onFeet: Bool = switch c.posture[i] { case .standing, .walking, .running, .aiming: true; case .striking: f.traits[Int(c.kind[i].rawValue)].infected; default: false }
            if onFeet, c.kind[i] != .dog, !f.isOwn(i), c.flags[i].isDisjoint(with: .limp | .airborne | .stray), f.step &- UInt64(g.seen) <= 2 {
                // Counted from the rounded place, so that a planted sole is drawn on one spot to the last digit.
                let shift = p - c.place[i], l = g.left + shift, r = g.right + shift, swinging = 1 - Int(g.stance)
                @inline(__always) func high(_ k: Int) -> Int8 { Int8(clamping: Int(((g.walking && k == swinging ? g.swing : g.z[k]) - g.raise) * 64)) }
                @inline(__always) func off(_ v: Float, _ from: Int16) -> Int8 { Int8(clamping: Int(fixed(v)) - Int(from)) }
                (body.leftX, body.leftY, body.rightX, body.rightY) = (off(l.x, body.x), off(l.y, body.y), off(r.x, body.x), off(r.y, body.y))
                (body.leftLift, body.rightLift, body.stands) = (high(0), high(1), g.walking ? 1 | 2 << g.stance : 7)
                body.sag = UInt8(g.sag * 64); if g.climbs { body.posture = Posture.climbing.rawValue } else if g.scrambles { body.posture = Posture.scrambling.rawValue; body.sag += 4 }
            }
            put(i, body)
        } }
        if timed { phases.poses = Self.ms(clock.now - start) }
    }

    /// Where everything solid that moves will be `seconds` from now, in the order of the numbers. What is not named is gone.
    public func drive(_ list: [Mover], over seconds: Float) { movers.tell(list, steps: Int((seconds / Frame.dt).rounded(.up))) }
    public var road: RoadNews { movers.news(perils) }
    /// Everything that falls, burns or hovers right now. What is not named is gone.
    public func warn(_ list: [Peril]) { perils.tell(list, stepCount) }

    /// Computed when asked for. Covers every column that shapes the future.
    public var stateHash: UInt64 {
        let c = store.columns, n = store.rows
        var h = fold(stepCount &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(n) << 32 ^ UInt64(store.live), c.place, n * 8)
        h = fold(h, c.height, n * 4); h = fold(h, c.velocity, n * 8); h = fold(h, c.lift, n * 4); h = fold(h, c.push, n * 4); h = fold(h, c.wish, n * 4); h = fold(h, c.generation, n * 4)
        for p in [c.goal, c.home, c.timer, c.yaw, c.stride, c.look, c.seat] { h = fold(h, p, n * 2) }
        h = fold(h, c.kind, n); h = fold(h, c.posture, n); h = fold(h, c.flags, n)
        h = fold(h, c.health, n); h = fold(h, c.fear, n); h = fold(h, c.infection, n)
        h = fold(h, travel, Self.spotLimit * Self.spotLimit * 4)
        h = fold(h, streams.now, streams.width * streams.depth * 16)
        h = movers.fold(windows.fold(sides.fold(life.fold(h, rows: n), rows: n)))
        h = folk.fold(perils.fold(h), c, rows: n); return fold(h, mood.now, mood.width * mood.depth * 16)
    }

    /// After a long absence the day has simply gone on: walkers are further along or elsewhere, and theatre is over.
    public func wake(after seconds: Double, input: SimInput) {
        guard seconds > 0.5 else { return }
        windows.release(frame, self); movers.release(frame, self); perils.forget()
        if seconds > 60 { play(.calm) } else { life.wake(frame) }
        sides.reopen()
        stepCount += UInt64(min(seconds, 1e9) * 30)
        let f = frame, c = f.c, room = Frame.room
        // Down off whatever they stood on.
        for i in 0..<f.rows where !f.isOwn(i) && c.gait[i].raise > 0 && c.gait[i].top == c.height[i] && c.posture[i] != .dead { c.height[i] -= c.gait[i].raise; c.gait[i].level() }
        // Who lies there, or is held by something, stays where he is.
        for i in 0..<f.rows where c.flags[i].contains(.alive) && !f.isOwn(i) && !c.flags[i].contains(.limp) && c.posture[i] != .working && c.posture[i] != .dead {
            c.velocity[i] = .zero; c.lift[i] = 0; c.push[i] = .zero; c.wish[i] = .zero; c.fear[i] = 0; c.flags[i].remove([.airborne, .stray, .fighting])
            let g = c.generation[i], away = Float(min(seconds, 60)), draw = keyed.bits(i, g, stepCount, .place)
            if seconds > 60 || f.ground.node(f.ground.cellOf(c.place[i]), c.height[i]) < 0 {
                if c.home[i] != Store.none { goIn(i); continue }        // Back among the others, below.
                // Visitors: anywhere in the city.
                for t in 0..<256 {
                    let r = Keyed.mix(draw &+ UInt64(t)), p = f.ground.low + SIMD2(Keyed.unit(r) * Float(f.ground.width), Keyed.unit(r << 24) * Float(f.ground.depth)) * Footing.cell, k = f.ground.cellOf(p)
                    if f.ground.z[k] > -.infinity, !f.ground.high[k], f.ground.clearance(p, Float(f.ground.z[k])).d >= room { c.place[i] = p; c.height[i] = Float(f.ground.z[k]); break }
                }
                if Keyed.unit(draw >> 3) < 0.45 { c.flags[i].insert(.lingering); c.timer[i] = UInt16(draw % 700) } else { c.flags[i].remove(.lingering); f.wander(i, c.place[i], g) }
                c.posture[i] = .standing; continue
            }
            // Whoever came down against a wall is not inside it afterwards.
            if f.ground.clearance(c.place[i], c.height[i]).d < Frame.bare { f.settle(i); if c.flags[i].contains(.stray) { continue } }
            // A short absence: as far along the way as the time allowed.
            guard !c.flags[i].contains(.lingering), c.posture[i] != .down else { continue }
            var left = away * traits[Int(c.kind[i].rawValue)].pace
            while left > 0, let h = f.heading(i, c.place[i], c.height[i]), h != .zero {
                let p = c.place[i] + h * 0.45; guard f.ground.clearance(p, c.height[i]).d >= room else { break }
                let n = f.ground.node(f.ground.cellOf(p), c.height[i]); guard n >= 0 else { break }
                c.place[i] = p; c.height[i] = Float(f.ground.z[n]); left -= 0.45
            }
        }
        for k in staff.indices { scatter(k) }
        step(input)
    }
}

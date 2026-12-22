import simd
import VoxelEngine

extension Frame {
    /// One body's step: what it wants, what the crowd lets it do, where that leaves it.
    @inline(__always) func move(_ i: Int) {
        var flags = c.flags[i]
        guard flags.contains(.alive) else { return }
        var trait = traits[Int(c.kind[i].rawValue)]
        if trait.mass > 100 { return }
        if impulseCount > 0, !flags.contains(.airborne), thrown(i, trait) { return }
        if flags.contains(.airborne) { return fly(i) }
        if flags.contains(.stray) { return stray(i) }

        let dt = Self.dt, p = c.place[i], z = c.height[i], v = c.velocity[i], g = c.generation[i], me = keyed.bits(i, g, 0, .pace), lead = leader(i)
        // Four lifelong traits: pace, the side of the street, nerve, and how close to a goal is close enough.
        let vigour = Float((lead == i ? me : keyed.bits(lead, c.generation[lead], 0, .pace)) & 0xFFFF) * (1 / 65536), side = Float(me >> 16 & 0xFFFF) * (2 / 65536) - 1
        let nerve = Float(me >> 32 & 0xFFFF) * (1 / 65536), ease = Float(me >> 48) * (1 / 65536)
        let shown = bearing(i)
        var posture = c.posture[i], way = SIMD2<Float>.zero, speed: Float = 0

        if c.infection[i] > 0, !trait.infected { posture = sicken(i, posture); trait = traits[Int(c.kind[i].rawValue)] }
        if posture == .down || posture == .rising {
            if c.infection[i] == 0 || trait.infected {
                if c.timer[i] > 0 { c.timer[i] -= 1 } else if posture == .down { posture = .rising; c.timer[i] = 18 } else { posture = .standing }
            }
        } else if (step &+ UInt64(i)) & (Self.think - 1) != 0 {      // Not its turn to think.
            let w = c.wish[i]
            if w != .zero {
                let u = SIMD2(Float(w.x), Float(w.y)) * (1 / 4096); speed = simd_length(u); way = u * (1 / speed)
                if posture == .standing, flags.isDisjoint(with: [.holding, .lingering]) { posture = .walking }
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

        // The crowd: what is around, and what lies ahead to the left and right.
        let near = density.around(p, without: SIMD4(1, shown.x, shown.y, trait.infected ? 1 : 0))
        if speed == 0, near.value.x < 0.15, simd_length_squared(v) < 1e-4 {       // Standing about with room to spare.
            c.velocity[i] = .zero; c.posture[i] = posture; c.flags[i] = flags; return
        }
        // Well away from walls the exact distance does not matter.
        let cell = ground.cellOf(p), open = ground.clear[cell] > 330 && abs(Float(ground.z[cell]) - z) < 0.3
        let wall = open ? (d: Float(1), away: SIMD2<Float>.zero) : ground.clearance(p, z)
        var want = SIMD2<Float>.zero, against: Float = 0
        // Held up for a second or two, people turn their shoulders: they take less room and push through slowly.
        let sidling: Float = speed > 0 && !trait.infected && flags.isDisjoint(with: [.lingering, .holding]) && posture != .running ? min(1, Float(c.timer[i]) * (1 / 15)) : 0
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
            speed *= max(0.12 + 0.33 * sidling, 1 - min(ta, tb) * (1 / Self.packed))
            want = l > 1e-3 ? turned / l * speed : .zero
        }
        var u = v + (want - v) * (dt / trait.ease)
        // From high pressure to low. Overdamped: it moves a body and leaves no swing behind.
        // The second bound is what one step can settle without overshooting on this lattice.
        var give = near.slope * -min(0.12 / (1 + 0.4 * near.value.x) + 0.05 * max(0, near.value.x - 4), 1.5 / max(1, near.value.x))
        give *= 1 - 0.6 * sidling
        // Among people coming the other way pressure may slow a body but never stop it, or two streams would lock.
        if against > 0 { let back = simd_dot(give, way), most = -speed * (1 - 0.6 * against); if back < most { give += way * (most - back) } }
        let g2 = simd_length_squared(give); if g2 > 1.44 { give *= 1.2 / g2.squareRoot() }
        // Shoulder to shoulder, one is carried along.
        if near.value.x > 3, near.value.y * way.x + near.value.z * way.y >= 0 { u += (SIMD2(near.value.y, near.value.z) / near.value.x - u) * min(0.12, 0.02 * (near.value.x - 3)) }
        var moved = u * dt + give * dt
        if flags.contains(.fighting) { moved += SIMD2(Float(c.push[i].x), Float(c.push[i].y)) }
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
        let n = ground.node(ground.cellOf(q), z)
        if n >= 0 { let h = Float(ground.z[n]); c.height[i] = z + max(-0.06, min(0.06, h - z)) }
        c.place[i] = q; c.velocity[i] = u
        let pace = simd_length(u)
        if pace > 0.12 { turn(i, u, 0.25); c.stride[i] &+= UInt16(min(8000, pace * dt * 65536 / 0.75)) }
        if posture == .walking, pace < 0.08 { posture = .standing }
        c.posture[i] = posture; c.flags[i] = flags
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
        if m.value.w < 1e-12 || l < 1e-3 { way = heading(i, p, z) ?? .zero; l = simd_length(way) }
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
        let g = c.generation[i], calm = c.fear[i] == 0 && mood.here(p).x < 0.2
        let m = calm ? (value: .zero, dx: .zero, dy: .zero) : mood.at(p), felt = min(255, m.value.x * 45)
        var fear = Float(c.fear[i])
        fear = felt > fear ? fear + (felt - fear) * 0.7 + 1 : max(felt, fear - 3.6)
        c.fear[i] = UInt8(max(0, min(255, fear)))
        let limit = 45 + 90 * nerve, running = posture == .running
        if fear > (running ? limit * 0.55 : limit) {
            // Pick a refuge on breaking, and another one when fear has got there first.
            let k = Int(c.goal[i])
            if !running || ((step &+ UInt64(i)) & 28 == 0 && (k >= spotCount || spots[k].fear > m.value.x)) {
                c.goal[i] = refuges[Int(keyed.bits(i, g, step, .errand) % 4)]
            }
            flags.remove(.lingering); posture = .running
            var away = SIMD2(-m.dx.x, -m.dy.x); let l = simd_length(away); away = l > 1e-6 ? away / l : .zero
            let near = min(1, m.value.x * 0.25), h = heading(i, p, z) ?? .zero
            var way = away * (0.25 + 0.9 * near) + h * (1.1 - 0.5 * near); let w = simd_length(way)
            if w < 0.05 { way = h } else { way /= w }
            return (way, trait.run * (0.72 + 0.5 * vigour))
        }
        if running { posture = .walking; flags.insert(.lingering); c.timer[i] = UInt16(5 + keyed.bits(i, g, step, .linger) % 22) }
        if flags.contains(.lingering) || Int(c.goal[i]) >= spotCount {
            if c.timer[i] > 0 {
                // Nobody lingers in a crush: it wears out the pause, and they move on.
                c.timer[i] -= min(c.timer[i], press(p) > 6 ? 12 : 1); posture = ease > 0.8 ? .seated : .standing
                guard Int(c.goal[i]) < spotCount else { return (.zero, 0) }
                let to = stand(i, lead, Int(c.goal[i])) - p, l = simd_length(to)
                if l > 0.3, l < 16 { posture = .walking; return (to / l, min(0.8, l)) }
                return (.zero, 0)
            }
            flags.remove(.lingering); c.timer[i] = 0; errand(i, p, g)
        }
        // Patience: whoever has stood in a jam for too long thinks of somewhere else to go.
        // The same count makes them turn sideways, long before.
        if simd_length_squared(c.velocity[i]) < 0.04 { c.timer[i] &+= 1; if c.timer[i] > 60 + UInt16(120 * nerve) { c.timer[i] = 0; errand(i, p, g) } } else if c.timer[i] > 0 { c.timer[i] -= 1 }
        posture = .walking
        let s = spots[Int(c.goal[i])], d = SIMD2(s.at.x, s.at.y) - p, close = s.half > 0 ? min(6, s.half) : 1 + 22 * ease * ease
        if simd_length_squared(d) < close * close, abs(z - s.at.z) < 1 {
            flags.insert(.lingering); c.timer[i] = pause(i, g)
            return (.zero, 0)
        }
        guard let h = heading(i, p, z) else {       // No way there: think of another place, though not on every turn.
            if (step &+ UInt64(i)) & 60 == 0 { errand(i, p, g) }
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
        return (way, pace)
    }

    /// The thickest crowd an arm's length away, on any side.
    @inline(__always) func press(_ p: SIMD2<Float>) -> Float {
        max(max(density.glance(p + SIMD2(1.1, 0)).x, density.glance(p - SIMD2(1.1, 0)).x), max(density.glance(p + SIMD2(0, 1.1)).x, density.glance(p - SIMD2(0, 1.1)).x))
    }

    /// Five places drawn and the easiest to get to taken, now and then a far one. Queues on the way count as distance.
    func errand(_ i: Int, _ p: SIMD2<Float>, _ g: UInt32) {
        // Most of a machine's people keep its hours; one in ten has business of their own.
        let home = Int(c.home[i]), lead = leader(i)
        if home < Int(Store.none), doors[home] != Store.none, keyed.bits(lead, c.generation[lead], 0, .errand) % 10 != 0 {
            c.goal[i] = hours(home).working ? doors[home] : breaks[home]; return
        }
        wander(i, p, g)
    }

    /// The day's rhythm: a machine's people work and take their break together, and neighbouring machines nearly so.
    @inline(__always) func hours(_ home: Int) -> (working: Bool, left: Int) {
        let day = 3000, t = (Int(step) + home / 3 * 1130 + home % 3 * 60) % day, work = day * 55 / 100
        return t < work ? (true, work - t) : (false, day - t)
    }
    /// How long to stay: until the bell, give or take a few seconds.
    @inline(__always) func pause(_ i: Int, _ g: UInt32) -> UInt16 {
        let draw = keyed.bits(i, g, step, .linger), home = Int(c.home[i])
        if home < Int(Store.none), doors[home] != Store.none, c.goal[i] == doors[home] || c.goal[i] == breaks[home] { return UInt16(hours(home).left / Int(Self.think) + 1 + Int(draw % 30)) }
        return UInt16(8 + draw % 700)
    }
    /// Rows come in fours, and some fours are twos and threes who walk together. Leader and followers share a chunk of work, so
    /// a follower may read its leader.
    @inline(__always) func leader(_ i: Int) -> Int {
        let l = i & ~3
        guard l != i, c.home[l] == c.home[i], c.home[i] != Store.none, c.flags[l].contains(.alive), c.kind[l] == .civilian else { return i }
        return UInt64(i & 3) <= keyed.bits(l, c.generation[l], 0, .side) % 4 ? l : i
    }
    /// Where one person waits at a place: in a line four deep along the front, or in their company's knot on the square.
    @inline(__always) func stand(_ i: Int, _ lead: Int, _ k: Int) -> SIMD2<Float> {
        let s = spots[k], at = SIMD2(s.at.x, s.at.y), r = keyed.bits(i, c.generation[i], 0, .post)
        if s.half == 0 { return c.place[i] }
        if !s.square {
            let out = SIMD2(-s.along.y, s.along.x)
            return at + s.along * ((Keyed.unit(r) * 2 - 1) * s.half) + out * (Float(r & 3) * 0.32 - 0.75)
        }
        let q = Keyed.mix(UInt64(i >> 4) &* 31 &+ UInt64(k)) % 24, a = Float(q) * 2.4, far = s.half * (Float(q) / 24).squareRoot(), b = Keyed.unit(r) * 2 * .pi
        return at + SIMD2(sin(a), cos(a)) * far + SIMD2(sin(b), cos(b)) * (0.35 + 0.35 * Keyed.unit(r << 20))
    }

    func wander(_ i: Int, _ p: SIMD2<Float>, _ g: UInt32) {
        guard spotCount > 0 else { return }
        var from = 0, nearest = Float.infinity
        for k in 0..<spotCount { let d = simd_distance_squared(SIMD2(spots[k].at.x, spots[k].at.y), p); if d < nearest { nearest = d; from = k } }
        let r = keyed.bits(i, g, step, .errand), row = travel + from * CrowdWorld.spotLimit
        @inline(__always) func pick(_ b: UInt64) -> Int { Int(Float(b & 0xFFF) * (1 / 4096) * Float(spotCount)) }
        var best = pick(r)
        if r >> 60 != 0 { for k in 1..<5 { let j = pick(r >> UInt64(12 * k)); if j != from, best == from || row[j] < row[best] { best = j } } }
        c.goal[i] = UInt16(best)
    }

    /// From bite to turning, about nine seconds. The body keeps its row, its id and its looks.
    @inline(__always) func sicken(_ i: Int, _ posture: Posture) -> Posture {
        if step & 1 == 0 { c.infection[i] += 1 }
        switch c.infection[i] {
        case 255:
            c.kind[i] = keyed.unit(i, c.generation[i], 0, .turn) < 0.12 ? .runner : .zombie
            c.flags[i].remove([.lingering, .holding, .fighting]); c.timer[i] = 12; return .rising
        case 90...: return .down
        default: return posture
        }
    }
}

/// The simulation: one table of bodies, stepped in a fixed order of phases.
///
///     edits -> paths -> input -> grid -> density -> moods -> giants -> touch -> move -> events
///
/// Phases that run on several threads are cut into the same pieces for any thread count, and each piece writes only its own.
public final class CrowdWorld: Simulation {
    public struct Phases { public var paths = 0.0, grid = 0.0, density = 0.0, moods = 0.0, touch = 0.0, move = 0.0, poses = 0.0 }
    /// Milliseconds spent by phase in the last step; filled only when `timed`.
    public private(set) var phases = Phases()
    public var timed = false

    let store: Store, solids: any Solids, footing: Footing, workers: Workers
    let keyed: Keyed
    private let grid: SpatialGrid, density: DensityField, mood: MoodField, streams: MoodField, paths: Fields
    private let traits: UnsafeMutablePointer<Trait>, impulses: UnsafeMutablePointer<Impulse>, spots: UnsafeMutablePointer<Spot>
    private let poses: UnsafeMutablePointer<CrowdPose>, travel: UnsafeMutablePointer<Float>, doors, breaks: UnsafeMutablePointer<UInt16>
    private var impulseCount = 0, spotCount = 0, refuges = SIMD4<UInt16>.zero
    private(set) var stepCount: UInt64 = 0
    private var seenRevision: UInt64, posed = false, truth = Truth(), settled = false
    private var residents: [Int] = [], giants: [Giant] = [], sieges: [Siege] = []
    private struct Giant { var id: BodyID, spot: Int, stride: Float, left: Bool }
    /// An outbreak still pouring out of its source.
    private struct Siege { var at: SIMD3<Float>, left: Int }

    public private(set) var events: [SimEvent] = [], details: [BodyDetail] = []
    public var focus: (low: SIMD2<Float>, high: SIMD2<Float>)? { didSet { posed = false } }

    static let spotLimit = 46, squares = 6, homes = 4096, impulseLimit = 32, chunk = 256, pathWork = 30_000

    /// `streets` are points known to be on the ground: everywhere reachable from them is walkable.
    public init(solids: any Solids, low: SIMD2<Float>, high: SIMD2<Float>, streets: [SIMD3<Float>], seed: UInt64, capacity: Int = 24_000, threads: Int = 1) {
        self.solids = solids; keyed = Keyed(seed: seed); store = Store(capacity: capacity); workers = Workers(count: threads)
        footing = Footing(low: low, high: high); footing.bake(solids, from: streets); seenRevision = solids.revision
        grid = SpatialGrid(low: low, high: high, capacity: capacity); density = DensityField(footing); mood = MoodField(footing); streams = MoodField(footing, MoodField.streams); paths = Fields(surface: Surface(low: [low.x, low.y, -4], high: [high.x, high.y, 40]))
        paths.surface.rebuildAll(solids); paths.refresh(solids, work: .max)
        traits = .allocate(capacity: 256); for k in 0..<256 { (traits + k).initialize(to: BodyKind(rawValue: UInt8(k)).map(Trait.of) ?? Trait()) }
        impulses = .allocate(capacity: Self.impulseLimit); spots = .allocate(capacity: Self.spotLimit); poses = .allocate(capacity: capacity)
        travel = .allocate(capacity: Self.spotLimit * Self.spotLimit); travel.initialize(repeating: 0, count: Self.spotLimit * Self.spotLimit)
        doors = .allocate(capacity: Self.homes); breaks = .allocate(capacity: Self.homes)
        doors.initialize(repeating: Store.none, count: Self.homes); breaks.initialize(repeating: Store.none, count: Self.homes)
        poses.initialize(repeating: CrowdPose(x: 0, y: 0, z: 0, yaw: 0, phase: 0, kind: .civilian, posture: .dead, look: 0, health: 0, generation: 0), count: capacity)
        events.reserveCapacity(256); giants.reserveCapacity(8); sieges.reserveCapacity(8)
    }
    deinit { traits.deallocate(); impulses.deallocate(); spots.deallocate(); poses.deallocate(); travel.deallocate(); doors.deallocate(); breaks.deallocate() }

    /// Bytes of simulation state, all fields included.
    public var bytes: Int { store.bytes + grid.bytes + footing.bytes + density.bytes + mood.bytes + streams.bytes + paths.bytes + store.capacity * 16 }
    public var population: Int { store.live }
    public var pathsBuilding: Bool { !paths.isSettled }

    // MARK: Step

    public func step(_ input: SimInput) {
        events.removeAll(keepingCapacity: true); posed = false
        let clock = ContinuousClock(); var last = clock.now
        @inline(__always) func lap(_ slot: WritableKeyPath<Phases, Double>) {
            guard timed else { return }
            let now = clock.now, d = now - last; last = now
            phases[keyPath: slot] = Double(d.components.attoseconds) * 1e-15
        }
        if solids.revision != seenRevision {
            for r in solids.dirty(since: seenRevision) { footing.rebake(solids, low: [r.low.x, r.low.y], high: [r.high.x, r.high.y]) }
            footing.homeward()
            seenRevision = solids.revision; mood.survey(footing); streams.survey(footing)
        }
        paths.refresh(solids, work: Self.pathWork)
        lap(\.paths)
        take(input)
        grid.build(store.columns, rows: store.rows)
        lap(\.grid)
        if stepCount % 300 == 150 { paths.weigh(grid) }     // Whole crowds go to the squares, so their ways bend around jams.
        splat()
        lap(\.density)
        if stepCount % 3 == 0 { mood.spread(workers); streams.spread(workers); if stepCount % 15 == 0 { survey() } }
        lap(\.moods)
        walkGiants()
        let f = frame, n = (f.rows + Self.chunk - 1) / Self.chunk
        workers.run(n) { k in for i in k * Self.chunk..<min(f.rows, (k + 1) * Self.chunk) { f.touch(i) } }
        lap(\.touch)
        workers.run(n) { k in for i in k * Self.chunk..<min(f.rows, (k + 1) * Self.chunk) { f.move(i) } }
        lap(\.move)
        for k in 0..<4 { stroll(Int(stepCount) * 4 + k) }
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
            guard let h = f.way(p, z, spots[b].goal), h != .zero else { cost += simd_distance(p, end) + 20; break }
            p += h; let n = v.node(v.cellOf(p), z); if n >= 0 { z = Float(v.z[n]) }
            let press = max(0, d.glance(p).x - 2.5); cost += 1 + 0.4 * press * press
        }
        travel[a * Self.spotLimit + b] = cost
    }

    private var frame: Frame {
        Frame(c: store.columns, rows: store.rows, step: stepCount, keyed: keyed, ground: footing.view, grid: grid.view, density: density.view,
              mood: mood.view, streams: streams.view, traits: traits, impulses: impulses, impulseCount: impulseCount, paths: paths, solids: solids, spots: spots, spotCount: spotCount, refuges: refuges, travel: travel, doors: doors, breaks: breaks)
    }

    /// Lay every body into the density lattice, in strips: first the even ones, then the odd ones, so neighbours never write together.
    private func splat() {
        density.slide(footing, keyed.unit(0, 0, stepCount, .side), keyed.unit(1, 0, stepCount, .side))
        let d = density.view, g = grid.view, c = store.columns, traits = traits, mood = mood, given = mood.given, coming = streams.given
        let binsPerStrip = DensityField.strip / 2, strips = (g.depth + binsPerStrip - 1) / binsPerStrip, feeding = stepCount % 3 == 0
        workers.run(strips) { s in
            let a = s * DensityField.strip * d.width, b = min(d.depth, (s + 1) * DensityField.strip) * d.width
            if a < b { (d.cells + a).update(repeating: .zero, count: b - a) }
        }
        func lay(_ s: Int) {
            for k in Int(g.starts[s * binsPerStrip * g.width])..<Int(g.starts[min(g.depth, (s + 1) * binsPerStrip) * g.width]) {
                let i = Int(g.order[k]), flags = c.flags[i]
                if flags.contains(.airborne) { continue }
                let p = c.place[i], v = Frame.bearing(c, i), t = traits[Int(c.kind[i].rawValue)]
                if t.mass > 100 { continue }
                d.add(p, SIMD4(1, v.x, v.y, t.infected ? 1 : 0))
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
        workers.run((strips + 1) / 2) { lay($0 * 2) }
        workers.run(strips / 2) { lay($0 * 2 + 1) }
        // A giant fills its space, so the crowd parts for it by the same law.
        for g in giants { let i = Int(g.id.index), p = c.place[i], v = c.velocity[i], r = 5
            let (m, _) = d.locate(p), x = m % d.width, y = m / d.width
            for b in max(0, y - r)...min(d.depth - 1, y + r) { for a in max(0, x - r)...min(d.width - 1, x + r) {
                let q = d.low + (SIMD2(Float(a), Float(b)) + 0.5) * Footing.cell, s = max(0, 1 - simd_distance_squared(q, p) / 6)
                d.cells[b * d.width + a] += SIMD4(1, v.x, v.y, 0) * (5 * s * s)
            } }
        }
    }

    /// How frightening each place is, and the four calmest as refuges.
    private func survey() {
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
        if !settled || input.truth.machines != truth.machines { house(input.truth.machines) }
        truth = input.truth
        for cue in input.cues { play(cue) }
        for k in sieges.indices {
            // They come up only where there is room, so a source pours as fast as its streets drain.
            for _ in 0..<min(40, sieges[k].left) where spawn(keyed.unit(sieges[k].left, 0, stepCount, .turn) < 0.12 ? .runner : .zombie, near: sieges[k].at, spread: 12, room: 5.5) != nil {
                sieges[k].left -= 1
            }
        }
        sieges.removeAll { $0.left <= 0 }
    }

    /// One person per gigabyte: each machine's people appear, or leave, as its memory says.
    private func house(_ machines: [Truth.Machine]) {
        if spotCount == 0, !machines.isEmpty { layOut(machines); paths.refresh(solids, work: .max) }
        let c = store.columns
        while residents.count < machines.count { residents.append(0) }
        for (k, m) in machines.enumerated() where k < Self.homes {
            if residents[k] > m.residents {
                for i in stride(from: store.rows - 1, through: 0, by: -1) where residents[k] > m.residents && c.home[i] == UInt16(k) && c.flags[i].contains(.alive) { remove(store.id(i)); residents[k] -= 1 }
            }
            while residents[k] < m.residents {
                // Companions appear together; on the first day everyone is already where the hour has them.
                let door = doors[k] == Store.none ? SIMD3((m.low.x + m.high.x) / 2, (m.low.y + m.high.y) / 2, m.low.z) : spots[Int(doors[k])].at
                guard let id = spawn(.civilian, near: door, spread: settled ? 3 : 10) else { break }
                let i = Int(id.index); c.home[i] = UInt16(k)
                frame.errand(i, c.place[i], id.generation)
                residents[k] += 1
            }
        }
        settled = settled || !machines.isEmpty
    }

    /// The places of the day: a door on one side of each machine, and the few most open spots of the city as squares.
    private func layOut(_ machines: [Truth.Machine]) {
        let v = footing.view, n = min(Self.spotLimit - Self.squares, machines.count)
        for k in 0..<n {
            let m = machines[k * machines.count / n], mid = (m.low + m.high) / 2, out: Float = 1.2
            let side = Int(keyed.bits(k, 0, 0, .place) % 4), wide = side >= 2
            addSpot([side == 0 ? m.low.x - out : (side == 1 ? m.high.x + out : mid.x), side == 2 ? m.low.y - out : (side == 3 ? m.high.y + out : mid.y), m.low.z],
                    along: [[0, 1], [0, -1], [1, 0], [-1, 0]][side] * -1, half: (wide ? m.high.x - m.low.x : m.high.y - m.low.y) * 0.42)
        }
        for _ in 0..<min(Self.squares, machines.count) {
            var best = -1, worth: Float = 0
            for c in stride(from: 0, to: v.base, by: 3) where v.clear[c] > 500 {
                let p = v.center(c); var apart: Float = 60
                for s in 0..<spotCount where spots[s].square { apart = min(apart, simd_distance(p, SIMD2(spots[s].at.x, spots[s].at.y))) }
                let w = Float(v.clear[c]) / 256 * (apart / 60); if w > worth { worth = w; best = c }
            }
            guard best >= 0 else { break }
            let p = v.center(best); addSpot([p.x, p.y, Float(v.z[best])], half: Float(v.clear[best]) / 256 * 1.3, square: true)
        }
        // Each machine's people go to the square that is nearest on foot; until paths exist, as the crow flies on their own side.
        for (k, m) in machines.enumerated() where k < Self.homes {
            let mid = SIMD2(m.low.x + m.high.x, m.low.y + m.high.y) / 2
            func nearest(_ square: Bool) -> UInt16 {
                var best = Store.none, d = Float.infinity
                for s in 0..<spotCount where spots[s].square == square { let e = simd_distance(mid, SIMD2(spots[s].at.x, spots[s].at.y)); if e < d { d = e; best = UInt16(s) } }
                return best
            }
            doors[k] = nearest(false); breaks[k] = nearest(true) == Store.none ? doors[k] : nearest(true)
        }
    }

    func addSpot(_ p: SIMD3<Float>, along: SIMD2<Float> = .zero, half: Float = 0, square: Bool = false) {
        guard spotCount < Self.spotLimit else { return }
        for k in 0..<spotCount { let d = simd_distance(spots[k].at, p); travel[k * Self.spotLimit + spotCount] = d; travel[spotCount * Self.spotLimit + k] = d }
        (spots + spotCount).initialize(to: Spot(goal: paths.goal([p], crowded: square, measured: false), at: p, along: along, half: half, square: square)); paths.prepare(spots[spotCount].goal, .person); spotCount += 1
    }

    private func play(_ cue: Cue) {
        switch cue {
        case let .outbreak(at, count): sieges.append(Siege(at: at, left: count))
        case let .kaiju(target):
            let door = Int(target) < Self.homes && doors[Int(target)] != Store.none ? Int(doors[Int(target)]) : 0
            guard spotCount > 0, let id = spawn(.kaiju, near: spots[door].at, spread: 6) else { return }
            giants.append(Giant(id: id, spot: busiest(awayFrom: store.columns.place[Int(id.index)]), stride: 0, left: false))
        case let .fire(at), let .crash(at), let .saucer(at):
            let m = mood.cellOf([at.x, at.y]); mood.given[m] += SIMD4(30, 40, 0, 0); events.append(.strike(at: at, force: 1))
        case .calm:
            sieges.removeAll(keepingCapacity: true)
            for g in giants { remove(g.id) }; giants.removeAll(keepingCapacity: true)
            let c = store.columns
            // The dream ends: visitors vanish, the city's own people are themselves again.
            for i in 0..<store.rows where c.flags[i].contains(.alive) {
                if c.home[i] == Store.none { remove(store.id(i)); continue }
                c.kind[i] = .civilian; c.infection[i] = 0; c.fear[i] = 0; c.flags[i].remove(.fighting)
            }
        }
    }

    private func remove(_ id: BodyID) { if store.contains(id) { store.remove(id); if events.count < 200 { events.append(.gone(id)) } } }

    /// A body on free ground about `at`. Tries a widening disc.
    @discardableResult func spawn(_ kind: BodyKind, near at: SIMD3<Float>, spread: Float, room: Float = .infinity) -> BodyID? {
        let v = footing.view, clear: Int16 = kind == .kaiju || kind == .golem ? 390 : 90
        for t in 0..<(room < .infinity ? 6 : 64) {
            let r = keyed.bits(store.rows &+ store.live << 20, UInt32(t), stepCount, .place), a = Keyed.unit(r) * 2 * .pi, far = Keyed.unit(r << 24).squareRoot() * spread * (1 + Float(t) / 16)
            let p = SIMD2(at.x, at.y) + SIMD2(sin(a), cos(a)) * far, n = v.node(v.cellOf(p), at.z)
            if n >= 0, v.clear[n] >= clear, v.clearance(p, Float(v.z[n])).d >= Frame.room, room == .infinity || density.view.glance(p).x < room { return dress(store.spawn(kind, at: p, height: Float(v.z[n]))) }
        }
        return nil
    }

    private func dress(_ id: BodyID?) -> BodyID? {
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

    /// Giants go where the people are.
    private func busiest(awayFrom p: SIMD2<Float>) -> Int {
        var best = 0, worth: Float = -1
        for k in 0..<spotCount { let d = simd_distance(p, [spots[k].at.x, spots[k].at.y]), w = spots[k].crowd / (20 + d); if d > 12, w > worth { worth = w; best = k } }
        return best
    }

    private func walkGiants() {
        let c = store.columns, v = footing.view
        for k in giants.indices {
            let i = Int(giants[k].id.index), t = traits[Int(c.kind[i].rawValue)]
            var p = c.place[i]; let z = c.height[i], s = spots[giants[k].spot]
            if simd_distance(p, [s.at.x, s.at.y]) < 6 { giants[k].spot = busiest(awayFrom: p); continue }
            // Streets are narrower than a giant's own size class allows; until it can break its way it takes people's streets.
            var way = paths.heading(from: [p.x, p.y, z], goal: s.goal, size: .person) ?? .zero
            let wall = v.clearance(p, z); if wall.d < 1.7 { way += wall.away * (1.7 - wall.d) }
            let u = c.velocity[i] + (way * t.pace - c.velocity[i]) * 0.1; c.velocity[i] = u
            p += u * Frame.dt; if v.clearance(p, z).d > 1 { c.place[i] = p; let n = v.node(v.cellOf(p), z); if n >= 0 { c.height[i] = Float(v.z[n]) } }
            let l = simd_length(u); if l > 0.1 { frame.turn(i, u, 0.1) }
            // A foot comes down every 2.6 units, beside the line of travel.
            giants[k].stride += l * Frame.dt; c.stride[i] = UInt16(truncatingIfNeeded: Int(giants[k].stride / 5.2 * 65536)); c.posture[i] = .walking
            if giants[k].stride - (giants[k].left ? 2.6 : 0) >= 2.6 || giants[k].stride >= 5.2 {
                if giants[k].stride >= 5.2 { giants[k].stride -= 5.2 }
                giants[k].left.toggle()
                let side = SIMD2(-u.y, u.x) / max(l, 0.1) * (giants[k].left ? 0.9 : -0.9), foot = c.place[i] + side + u / max(l, 0.1) * 0.8
                impulse(at: [foot.x, foot.y, z], radius: 5.5, strength: 6); events.append(.step(at: [foot.x, foot.y, z], mass: t.mass))
            }
        }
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
                                                 look: b.look, health: b.health, generation: b.generation) } empty: { out[$0].generation = 0 }
            posed = true
        }
        return body(UnsafeBufferPointer(start: poses, count: store.rows))
    }

    public func writeCrowd(into buffer: UnsafeMutableBufferPointer<CrowdBody>) -> Int {
        guard store.rows > 0 else { return 0 }
        precondition(buffer.count >= store.rows, "the crowd needs room for \(store.rows) rows, not \(buffer.count)")
        let out = buffer.baseAddress!
        present { out[$0] = $1 } empty: { out[$0].generation = 0 }
        return store.rows
    }

    /// Every row as it should be drawn, in chunks over the threads.
    @inline(__always) private func present(_ put: (Int, CrowdBody) -> Void, empty: (Int) -> Void) {
        let clock = ContinuousClock(), start = clock.now
        let f = frame, c = f.c, focus = focus, n = (f.rows + Self.chunk - 1) / Self.chunk
        workers.run(n) { k in for i in k * Self.chunk..<min(f.rows, (k + 1) * Self.chunk) {
            guard c.flags[i].contains(.alive) else { empty(i); continue }
            var p = c.place[i]
            if let focus {      // Fades in over three units, so nobody jumps as the window passes.
                let inside = min((p - focus.low).min(), (focus.high - p).min())
                if inside > 0 { p += f.spread(i) * min(1, inside / 3) }
            }
            @inline(__always) func fixed(_ v: Float) -> Int16 { Int16(truncatingIfNeeded: Int32(max(-32768, min(32767, v * 64)))) }
            put(i, CrowdBody(x: fixed(p.x), y: fixed(p.y), z: fixed(c.height[i]), yaw: UInt8(c.yaw[i] >> 8), phase: UInt8(c.stride[i] >> 8), kind: c.kind[i].rawValue,
                             posture: c.posture[i].rawValue, look: c.look[i], health: c.health[i], generation: UInt8(truncatingIfNeeded: c.generation[i])))
        } }
        if timed { phases.poses = Double((clock.now - start).components.attoseconds) * 1e-15 }
    }

    /// Computed when asked for. Covers every column that shapes the future.
    public var stateHash: UInt64 {
        let c = store.columns, n = store.rows
        var h = fold(stepCount &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(n) << 32 ^ UInt64(store.live), c.place, n * 8)
        h = fold(h, c.height, n * 4); h = fold(h, c.velocity, n * 8); h = fold(h, c.lift, n * 4); h = fold(h, c.push, n * 4); h = fold(h, c.wish, n * 4); h = fold(h, c.generation, n * 4)
        for p in [c.goal, c.home, c.timer, c.yaw, c.stride, c.look] { h = fold(h, p, n * 2) }
        h = fold(h, c.kind, n); h = fold(h, c.posture, n); h = fold(h, c.flags, n)
        h = fold(h, c.health, n); h = fold(h, c.fear, n); h = fold(h, c.infection, n)
        h = fold(h, travel, Self.spotLimit * Self.spotLimit * 4)
        h = fold(h, streams.now, streams.width * streams.depth * 16)
        return fold(h, mood.now, mood.width * mood.depth * 16)
    }

    /// After a long absence the day has simply gone on: walkers are further along or elsewhere, and theatre is over.
    public func wake(after seconds: Double, input: SimInput) {
        guard seconds > 0.5 else { return }
        if seconds > 60 { play(.calm) }
        stepCount += UInt64(min(seconds, 1e9) * 30)
        let f = frame, c = f.c, room = Frame.room
        for i in 0..<f.rows where c.flags[i].contains(.alive) {
            c.velocity[i] = .zero; c.lift[i] = 0; c.push[i] = .zero; c.wish[i] = .zero; c.fear[i] = 0; c.flags[i].remove([.airborne, .stray, .fighting])
            let g = c.generation[i], away = Float(min(seconds, 60)), draw = keyed.bits(i, g, stepCount, .place)
            if seconds > 60 || f.ground.node(f.ground.cellOf(c.place[i]), c.height[i]) < 0 {        // Anywhere in the city.
                for t in 0..<256 {
                    let r = Keyed.mix(draw &+ UInt64(t)), p = f.ground.low + SIMD2(Keyed.unit(r) * Float(f.ground.width), Keyed.unit(r << 24) * Float(f.ground.depth)) * Footing.cell, k = f.ground.cellOf(p)
                    if f.ground.z[k] > -.infinity, f.ground.clearance(p, Float(f.ground.z[k])).d >= room { c.place[i] = p; c.height[i] = Float(f.ground.z[k]); break }
                }
                if Keyed.unit(draw >> 3) < 0.45 { c.flags[i].insert(.lingering); c.timer[i] = UInt16(draw % 700) } else { c.flags[i].remove(.lingering); f.errand(i, c.place[i], g) }
                c.posture[i] = .standing; continue
            }
            // A short absence: as far along the way as the time allowed.
            guard !c.flags[i].contains(.lingering), c.posture[i] != .down else { continue }
            var left = away * traits[Int(c.kind[i].rawValue)].pace
            while left > 0, let h = f.heading(i, c.place[i], c.height[i]), h != .zero {
                let p = c.place[i] + h * 0.45; guard f.ground.clearance(p, c.height[i]).d >= room else { break }
                let n = f.ground.node(f.ground.cellOf(p), c.height[i]); guard n >= 0 else { break }
                c.place[i] = p; c.height[i] = Float(f.ground.z[n]); left -= 0.45
            }
        }
        step(input)
    }
}

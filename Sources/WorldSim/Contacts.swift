import simd
import VoxelEngine

/// A push over an area: a stomp, a sweep, a blast. Every body inside takes its own share by mass and distance.
struct Impulse { var center: SIMD2<Float>, radius, strength, height: Float }

/// Everything a phase reads, as plain values and pointers. Copied once per step.
struct Frame {
    static let dt: Float = 1 / 30, gravity: Float = 4.2
    let c: Columns, rows: Int, step: UInt64, keyed: Keyed
    let ground: Footing.View, grid: SpatialGrid.View, density: DensityField.View, mood: MoodField.View, streams: MoodField.View
    let traits: UnsafeMutablePointer<Trait>
    let impulses: UnsafeMutablePointer<Impulse>, impulseCount: Int
    let paths: Fields, solids: any Solids, roofs: RoofView
    let spots: UnsafeMutablePointer<Spot>, spotCount: Int, refuges: SIMD4<UInt16>
    /// Walking distance between places, longer where it is crowded: `spotLimit` rows from, columns to.
    let travel: UnsafeMutablePointer<Float>
    /// The free nodes of each place, `mostCells` apart, and the storeys they lie on.
    let cells: UnsafeMutablePointer<Int32>, cellOfNode: Footing.Cells
    /// Where the living are thickest: the infected far from any scent go there, round walls and through breaches.
    let prey: GoalID?
    let dread: Dread
    let movers: Movers.View
    /// Night, and rain or snow, 0 to 1, as the sky shows them.
    let dark: Float, wet: Float
    /// How far one sees now, as a share of a clear day, and how fast one gets on over wet ground.
    var sight: Float { (1 - 0.35 * dark) * (1 - 0.2 * wet) }
    var grip: Float { 1 - 0.12 * wet }
    /// Read only here: who is at a meal, so the horde's push leaves them to finish it. Nobody writes a mind in this phase.
    let minds: UnsafePointer<Mind>
    /// By row: the generation that lives by the God Box's law instead of the crowd's. See `Folk`.
    let own: UnsafePointer<UInt32>
    @inline(__always) func isOwn(_ i: Int) -> Bool { own[i] == c.generation[i] }
}

/// How a kind of body moves. Units and seconds.
struct Trait {
    var pace: Float = 0.8, run: Float = 2.2, radius: Float = 0.14, mass: Float = 1, ease: Float = 0.3, infected = false
    static func of(_ k: BodyKind) -> Trait {
        switch k {
        case .zombie: Trait(pace: 0.75, run: 1.35, ease: 0.45, infected: true)
        case .runner: Trait(pace: 1.2, run: 2.5, ease: 0.3, infected: true)
        case .rifle, .hazmat, .firefighter, .medic: Trait(pace: 0.9, run: 2, mass: 1.2)
        case .heavy: Trait(pace: 0.7, run: 1.3, mass: 2)
        case .dog: Trait(pace: 1.2, run: 3, mass: 0.4)
        case .golem, .kaiju: Trait(pace: 2.4, run: 3, radius: 1.5, mass: 400)
        case _ where k.isOfTheRealm: { let n = Nature.of(k); return Trait(pace: n.pace, run: n.run, radius: n.radius, mass: min(99, n.mass)) }()
        default: Trait()
        }
    }
    static let reach: Float = 0.5
}


extension Frame {
    /// Exact contacts. Reads its neighbours' places, postures and kinds, which nobody writes in this phase, and writes only its own row.
    @inline(__always) func touch(_ i: Int) {
        feel(i)
        let flags = c.flags[i]
        guard flags.contains(.alive), flags.isDisjoint(with: [.airborne, .stray, .limp]), !isOwn(i) else { return }
        let p = c.place[i], mine = traits[Int(c.kind[i].rawValue)]
        guard mine.mass < 100 else { return }
        let here = density.cells[density.locate(p).0]
        // Someone of the other side can only be in reach where the field holds both.
        let close = here.w > 0.02 && here.x - here.w > 0.02
        // A horde keeps its bodies apart on its own too, or nobody could tell them from each other.
        guard close || mine.infected || flags.contains(.fighting) else { return }
        // Searching every neighbour of every infected body each step costs more than the fight may spend.
        // A quarter of them each step, by row, so no single step bears the whole horde.
        if mine.infected && !close && !flags.contains(.fighting) && ((step &+ UInt64(i)) & 3) != 0 { return }
        let z = c.height[i], reach = Trait.reach
        var push = SIMD2<Float>.zero, foes = 0
        grid.near(p, reach) { j in
            guard j != i else { return true }
            let away = p - c.place[j], d2 = simd_length_squared(away)
            guard d2 < reach * reach, abs(c.height[j] - z) < 0.6, c.posture[j] != .dead else { return true }
            let theirs = traits[Int(c.kind[j].rawValue)]
            if theirs.infected != mine.infected { foes += 1 }
            let kin = mine.infected && theirs.infected, room = kin && reaches(i) && reaches(j) ? min(c.gait[i].raise, c.gait[j].raise) > 0.1 ? Self.heaped : Self.arms : mine.radius + theirs.radius
            if d2 < room * room, abs(c.height[j] - z) < Self.over {
                let d = d2.squareRoot()
                // Softly among themselves: in a pack everyone is pushed from all sides at once.
                push += (d > 1e-4 ? away / d : apart(i, j)) * ((room - d) * (kin ? 0.2 : theirs.mass / (mine.mass + theirs.mass)))
            }
            return true
        }
        let l = simd_length(push)
        if l > 0.08 { push *= 0.08 / l }
        c.push[i] = SIMD2(Float16(push.x), Float16(push.y))
        if foes > 0 { c.flags[i].insert(.fighting) } else { c.flags[i].remove(.fighting) }
    }

    /// How far apart two of the horde stand, whose arms reach out before them. Over a meal or up a wall they stay shoulder to shoulder.
    static let arms: Float = 0.4
    /// And how close they lie to each other up on a heap.
    static let heaped: Float = 0.3
    /// Shoulder to shoulder up a wall, and all through a meal: from the invitation until they leave it, which includes the walk there.
    @inline(__always) func reaches(_ i: Int) -> Bool {
        c.posture[i] != .climbing && !(minds[i].generation == c.generation[i] && minds[i].act == .feeding)
    }

    /// Two bodies on the same spot part along a direction both agree on.
    @inline(__always) func apart(_ i: Int, _ j: Int) -> SIMD2<Float> {
        let a = Keyed.unit(Keyed.mix(UInt64(min(i, j)) << 32 | UInt64(max(i, j)))) * 2 * .pi
        return SIMD2(sin(a), cos(a)) * (i < j ? 1 : -1)
    }

    /// Throws a body when an impulse reaches it. True when it left the ground.
    @inline(__always) func thrown(_ i: Int, _ trait: Trait) -> Bool {
        let p = c.place[i]
        for k in 0..<impulseCount {
            let m = impulses[k], d = p - m.center, l2 = simd_length_squared(d)
            guard l2 < m.radius * m.radius, abs(c.height[i] - m.height) < 2 else { continue }
            let l = l2.squareRoot(), share = m.strength * (1 - l / m.radius) / trait.mass
            guard share > 0.25 else { continue }
            let luck = keyed.unit(i, c.generation[i], step, .stumble), way = l > 0.01 ? d / l : apart(i, i + 1)
            c.velocity[i] = (way + SIMD2(-way.y, way.x) * (luck - 0.5) * 0.7) * share * (0.7 + 0.6 * luck)
            c.lift[i] = share * (0.5 + 0.5 * luck)
            c.flags[i].insert(.airborne); c.flags[i].remove(.lingering | .fighting | .stray); c.posture[i] = .down
            return true
        }
        return false
    }

    /// Ballistic flight against the real solids: bounces off walls, comes down on whatever is there.
    func fly(_ i: Int) {
        let dt = Self.dt, body: Float = 0.3
        c.lift[i] -= Self.gravity * dt
        let from = SIMD3(c.place[i].x, c.place[i].y, c.height[i] + body)
        let v = SIMD3(c.velocity[i].x, c.velocity[i].y, c.lift[i])
        var to = from + v * dt
        let edge = ground.low + 0.6, far = ground.low + SIMD2(Float(density.width), Float(density.depth)) * Footing.cell - 0.6
        let inside = simd_clamp(SIMD2(to.x, to.y), edge, far)
        if inside.x != to.x { c.velocity[i].x *= -0.3 }; if inside.y != to.y { c.velocity[i].y *= -0.3 }
        to.x = inside.x; to.y = inside.y
        // Look a body's half-width past the end, so the centre stops short of a wall.
        let ray = to - from, l = simd_length(ray)
        if l > 1e-5, let hit = solids.trace(from: from, to: from + ray * ((l + 0.29) / l)) {
            let n = hit.normal
            if n.z < 0.5 {
                let into = simd_dot(v, n), t = max(0, simd_dot(hit.point - from, ray / l) - 0.29)
                to = from + ray * (t / l)
                if into < 0 { let b = (v - n * into * 1.3) * 0.7; c.velocity[i] = SIMD2(b.x, b.y); c.lift[i] = b.z }
            }
        }
        let under = solids.support([to.x, to.y, to.z]).z
        c.place[i] = SIMD2(to.x, to.y)
        guard to.z - body <= under || c.lift[i] < 0 && to.z - body - under < 0.02 else { c.height[i] = to.z - body; return }
        c.height[i] = under
        if c.lift[i] < -1.6 { c.lift[i] *= -0.3; c.velocity[i] *= 0.6; return }      // One good bounce.
        c.lift[i] = 0; c.velocity[i] = .zero; c.flags[i].remove(.airborne)
        c.posture[i] = .down; c.timer[i] = UInt16(40 + keyed.bits(i, c.generation[i], step, .linger) % 80)
        settle(i)
    }

    /// After landing: on the surface, or astray on a roof or in the bay.
    func settle(_ i: Int) {
        if case let n = ground.node(ground.cellOf(c.place[i]), c.height[i]), n >= 0, !isStranded(i, n) {
            var p = c.place[i]
            for _ in 0..<6 { let (d, away) = ground.clearance(p, c.height[i]); if d >= Self.room { break }; p += away * (Self.room + 0.02 - d) }
            if ground.clearance(p, c.height[i]).d >= Self.bare { c.place[i] = p; return }
        }
        c.flags[i].insert(.stray)
    }
    /// Distance kept from walls, and the least that still counts as standing free.
    static let room: Float = 0.27, bare: Float = 0.22

    /// On a roof by accident: only residents and those with a place there have a door to go down by.
    @inline(__always) func isStranded(_ i: Int, _ n: Int) -> Bool { ground.high[n] && (c.home[i] == Store.none || traits[Int(c.kind[i].rawValue)].infected) && !RoofView.isUp(c.goal[i]) }

    /// Off the walkable surface: swim or walk straight back, over whatever is in the way.
    func stray(_ i: Int) {
        let p = c.place[i], z = c.height[i], cell = ground.cellOf(p)
        let n = ground.node(cell, z), stranded = n >= 0 && isStranded(i, n)
        if n >= 0, !stranded, ground.clearance(p, z).d >= Self.bare { c.flags[i].remove(.stray); c.posture[i] = .rising; c.timer[i] = 15; return }
        var way = SIMD2<Float>.zero
        if stranded || ground.z[cell] == -.infinity { let b = ground.back[cell]; way = SIMD2(Float(b.x), Float(b.y)) / 127 } else { way = ground.clearance(p, z).away }
        let level = solids.water(at: p), afloat = level.map { z <= $0 + 0.05 } ?? false
        let next = p + way * ((afloat ? 0.7 : 0.9) * Self.dt)
        c.velocity[i] = way * 0.8
        if solids.isSolid([next.x + way.x * 0.2, next.y + way.y * 0.2, z + 0.36]) {
            c.height[i] = z + 0.9 * Self.dt; c.posture[i] = .climbing; return
        }
        c.place[i] = next
        var under = solids.support([next.x, next.y, z + 0.35]).z
        if let level = solids.water(at: next) { under = max(under, level - 0.4) }
        c.posture[i] = afloat ? .wading : .walking
        if under < z - 0.4 { c.flags[i].insert(.airborne); c.flags[i].remove(.stray); c.lift[i] = 0 } else { c.height[i] = under }
    }

    /// Where bodies in the camera's window should be drawn so that nobody overlaps. Never written back: it depends only on
    /// the present places, so it moves as smoothly as they do and the history does not know it exists.
    func spread(_ i: Int) -> SIMD2<Float> {
        guard c.flags[i].isDisjoint(with: [.airborne, .stray, .limp]) else { return .zero }
        let p = c.place[i], z = c.height[i], r = traits[Int(c.kind[i].rawValue)].radius, sick = traits[Int(c.kind[i].rawValue)].infected && r < 1 && reaches(i)
        var push = SIMD2<Float>.zero
        grid.near(p, sick ? Self.arms : 0.28) { j in
            guard j != i, abs(c.height[j] - z) < Self.over else { return true }
            let away = p - c.place[j], d2 = simd_length_squared(away), theirs = traits[Int(c.kind[j].rawValue)], room = sick && theirs.infected && theirs.mass < 100 && reaches(j) ? min(c.gait[i].raise, c.gait[j].raise) > 0.1 ? Self.heaped : Self.arms : r + min(0.14, theirs.radius)
            if d2 < room * room { let d = d2.squareRoot(); push += (d > 1e-4 ? away / d : apart(i, j)) * ((room - d) * 0.5) }
            return true
        }
        let l = simd_length(push)
        if l > 0.14 { push *= 0.14 / l }
        // Making room for a neighbour never puts anybody into a car.
        return ground.clearance(p + push, z).d >= Self.bare && (movers.count == 0 || movers.out(p + push, z, r, ground) == nil) ? push : .zero
    }
}

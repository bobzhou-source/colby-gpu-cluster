import simd
import VoxelEngine

// Running from the horde: where it is, which way is away from it, and where to hide.

/// For every cell of the foe map with a horde near: the nearest of its cells and the way away from all of them. The horde in the
/// street and the one on walls and roofs are kept apart, so that a climber close by does not hide the street full of them behind him.
/// Without a horde it costs nothing.
struct Dread: @unchecked Sendable {
    /// Cells of the horde count this far; people run from nearer than `heard` and lose no sleep over what is beyond `faint`.
    static let reach = 6, heard: Float = 18, faint: Float = 23, storeys: Float = 3.5
    /// A horde this far below a roof is still in the street, not on the roof.
    static let onTheRoof: Float = 1.2
    let low: SIMD2<Float>, width, depth: Int, cells: UnsafeMutablePointer<SIMD4<Float>>, isThere: Bool
    /// Other things to run from, each as far off as a horde that frightens as much.
    var perils: Perils.View? = nil

    /// How far the horde is from `p`, and the way from it. One far below or above, at the foot of the roof or on another deck, is none.
    @inline(__always) func at(_ p: SIMD2<Float>, _ z: Float, within band: Float = Dread.storeys) -> (far: Float, away: SIMD2<Float>) {
        let horde = horde(p, z, within: band); guard let other = perils?.at(p, z), other.far < horde.far else { return horde }
        return other
    }
    @inline(__always) private func horde(_ p: SIMD2<Float>, _ z: Float, within band: Float) -> (far: Float, away: SIMD2<Float>) {
        guard isThere else { return (.infinity, .zero) }
        let q = (p - low) / Life.mapCell, k = min(depth - 1, max(0, Int(q.y))) * width + min(width - 1, max(0, Int(q.x)))
        let street = cells[k], up = cells[width * depth + k]
        let d0 = abs(street.w - z) < band ? simd_distance(p, SIMD2(street.x, street.y)) : .infinity, d1 = abs(up.w - z) < band ? simd_distance(p, SIMD2(up.x, up.y)) : .infinity
        let far = min(d0, d1), e = d0 <= d1 ? street : up; guard far < .infinity else { return (.infinity, .zero) }
        // Close up the nearest of them decides, further off all of them together.
        let d = p - SIMD2(e.x, e.y), all = Frame.bearing(e.z)
        let near = max(0, 1 - far / 10), way = all * (1 - near) + (far > 0.1 ? d / far : all) * near, l = simd_length(way)
        return (far, l > 0.05 ? way / l : all)
    }
    /// Fear, 0...255, of a horde this far off.
    static let none: Float = -9999
    @inline(__always) static func fear(_ far: Float) -> Float { far >= faint ? 0 : far <= heard ? 255 - 100 * far / heard : 155 * (faint - far) / (faint - heard) }
}

extension Frame {
    @inline(__always) static func bearing(_ a: Float) -> SIMD2<Float> { SIMD2(cos(a), sin(a)) }

    /// Along the edge when the way off it points over the drop. Nobody chooses to go over.
    @inline(__always) func alongEdge(_ p: SIMD2<Float>, _ z: Float, _ away: SIMD2<Float>) -> SIMD2<Float> {
        let wall = ground.clearance(p, z)
        guard wall.d < 0.9, simd_dot(away, wall.away) < 0, simd_length_squared(wall.away) > 1e-8 else { return away }
        let along = SIMD2(-wall.away.y, wall.away.x)
        return simd_normalize(along * (simd_dot(away, along) >= 0 ? 1 : -1) + wall.away * 0.3)
    }

    /// At a wall or an edge with no speed left, and the way off points past it.
    @inline(__always) func isCornered(_ i: Int, _ p: SIMD2<Float>, _ z: Float, _ away: SIMD2<Float>) -> Bool {
        guard simd_length_squared(c.velocity[i]) < 0.02 else { return false }
        let wall = ground.clearance(p, z); return wall.d < 0.9 && simd_dot(away, wall.away) < 0 }

    /// Where to run: their own door when it is near and not past the horde, or else the place that lies best away from it.
    func haven(_ i: Int, _ p: SIMD2<Float>, _ z: Float, _ away: SIMD2<Float>) -> (goal: UInt16, seat: UInt16) {
        var best = -1, worth: Float = 0.1, seat = Seat.none
        func look(_ k: Int, _ bonus: Float) {
            let s = SIMD2(spots[k].at.x, spots[k].at.y), to = s - p, l = simd_length(to); guard l > 3 || bonus > 0, dread.at(s, spots[k].at.z).far > Dread.heard else { return }
            let along = l > 3 ? simd_dot(to / l, away) : 0, luck = Float(Keyed.mix(UInt64(i) << 16 | UInt64(k)) & 0xFF) * (0.4 / 255)
            let v = along - abs(l - 30) / 100 + luck + bonus; guard along > -0.1, v > worth, let way = way(p, z, spots[k].goal), simd_dot(way, away) > -0.3 || way == .zero else { return }
            worth = v; best = k; seat = bonus > 0 ? Seat.homeward : Seat.none
        }
        for k in 0..<spotCount { let own = spots[k].home >= 0 && Int(spots[k].home) == Int(c.home[i]); look(k, own ? 0.8 : 0) }
        return best >= 0 ? (UInt16(best), seat) : (refuges[Int(keyed.bits(i, c.generation[i], step, .errand) % 4)], Seat.none)
    }

    /// The way of someone running: from the horde, round corners, and never through it.
    @inline(__always) func flight(_ i: Int, _ p: SIMD2<Float>, _ z: Float, _ far: Float, _ away: SIMD2<Float>) -> SIMD2<Float> {
        var h = heading(i, p, z) ?? .zero; let against = simd_dot(h, away)
        // Held up at a wall: only the way round it helps.
        if simd_length_squared(c.velocity[i]) < 0.09, h != .zero, against > -0.5 || (step >> 5) & 1 == 0 { return h }
        if against < 0 { h -= away * against }
        let near = max(0, 1 - far / 9), way = away * (0.35 + 0.8 * near) + h * (1 - 0.6 * near), l = simd_length(way)
        return l > 0.05 ? way / l : away
    }
}

extension CrowdWorld {
    /// For tests and measurements: how the city's unarmed take a horde nearby, and which soldiers have nothing to do and why.
    struct Nerves { var near = 0, calm = 0, toward = 0, hidden = 0, idle = 0, soldiers = 0, why: [String: Int] = [:], who: [String: Int] = [:] }
    func nerves(within reach: Float = 15) -> Nerves {
        let c = store.columns, f = frame; var n = Nerves()
        let horde = (0..<store.rows).filter { c.flags[$0].contains(.alive) && traits[Int(c.kind[$0].rawValue)].infected && c.posture[$0] != .dead }.map { SIMD3(c.place[$0].x, c.place[$0].y, c.height[$0]) }
        guard !horde.isEmpty else { return n }
        for k in staff.indices { n.hidden += max(0, staff[k].inside - staff[k].atWork) }
        for i in 0..<store.rows where c.flags[i].contains(.alive) && Life.isPerson(c.kind[i]) && !traits[Int(c.kind[i].rawValue)].infected && c.infection[i] == 0 {
            let post = c.posture[i]; guard post != .working, post != .dead, post != .down, post != .rising, c.flags[i].isDisjoint(with: [.limp, .airborne, .stray]) else { continue }
            // Up on a roof the horde has not come up to they keep down instead of running.
            if RoofView.isUp(c.goal[i]), roofs.view.horde[RoofView.roof(c.goal[i])] == 0 { continue }
            var best = horde[0], far = Float.infinity; let p = c.place[i]
            // On a roof only a horde within reach of this floor counts. A street horde under a low roof does not.
            let band = RoofView.isUp(c.goal[i]) ? Dread.onTheRoof : Dread.storeys
            for z in horde { let d = simd_distance_squared(SIMD2(z.x, z.y), p) + (abs(z.z - c.height[i]) < band ? 0 : 1e6); if d < far { far = d; best = z } }
            far = far.squareRoot(); let to = SIMD2(best.x, best.y) - p, v = c.velocity[i]
            if Life.isArmed(c.kind[i]) {
                n.soldiers += 1
                guard far > 12, life.minds[i].act == .none, life.target(f, i) == nil, simd_length(v) < 0.2 else { continue }
                n.idle += 1; n.why[life.reason(f, i, sides), default: 0] += 1
            } else if far <= reach, life.minds[i].act == .none {
                n.near += 1
                if post != .running { n.calm += 1; n.who["\(c.kind[i]) \(post) fear \(c.fear[i] / 32 * 32)", default: 0] += 1 } else if simd_dot(v, to) > 0.5 * far { n.toward += 1 }
            }
        }
        return n
    }
}

extension Life {
    /// Why a soldier's squad stays where it is.
    func reason(_ f: Frame, _ i: Int, _ sides: Sides) -> String {
        let s = Int(minds[i].squad); guard s < squadCount else { return "no squad" }
        let q = squads[s]; if q.bound > 0 { return "on the move" }
        if q.threat < .infinity, Int(q.seeing) * 4 >= Int(q.count) { return "others of the squad see them" }
        guard sides.isAwake, sides.group(i, f.c.generation[i]) != nil else { return "not measured" }
        let p = f.c.place[i], z = f.c.height[i]
        guard let quarry = sides.quarry else { return "no quarry" }
        guard let way = f.way(p, z, quarry) else { return "no way" }
        if way == .zero { return simd_distance(p, q.anchor) < 3 ? "way zero" : "way zero, off the anchor" }
        if sides.march(f, from: p, z, { isFree(f, p, $0, z) }) == nil { return "steps blocked" }
        return q.threat < 7 ? "too close" : "free to go"
    }
}

import simd
import VoxelEngine

/// Only the realm knows whose house this is and who will take offence.
public protocol ShotWatch: AnyObject {
    func protects(_ point: SIMD3<Float>, radius: Float, by: BodyID?, camp: UInt16) -> Bool
    func kindle(_ tile: Int)
    func stray(_ victim: BodyID, by: BodyID?, camp: UInt16, at: SIMD3<Float>)
}
public protocol Landing {
    func callAsFunction(_ victim: BodyID?, _ point: SIMD3<Float>, _ object: InstanceID?)
}

/// No store rows or closures in a saved game. The owner supplies the encoding
/// for identities and game effects; WorldSim owns only the physical state.
public struct SavedShot<ID: Codable, Effect: Codable>: Codable {
    var shot: Shot, at, velocity: SIMD3<Float>, harm, leaves: Float, by, intended: ID?, camp, left: UInt16, effect: Effect?
}

extension CrowdWorld {

    public func saveShots<ID, Effect>(identity: (BodyID) -> ID, effect: (any Landing) -> Effect) -> [SavedShot<ID, Effect>] {
        folk.flying.map { m in SavedShot(shot: m.shot, at: m.at, velocity: m.velocity, harm: m.harm, leaves: m.leaves,
            by: m.by.map(identity), intended: m.intended.map(identity), camp: m.camp, left: m.left, effect: m.land.map(effect)) }
    }
    public func resumeShots<ID, Effect>(_ shots: [SavedShot<ID, Effect>], identity: (ID) -> BodyID?, effect: (Effect) -> any Landing) {
        for m in folk.flying where m.row >= 0 { store.remove(BodyID(index: UInt32(m.row), generation: m.generation)) }
        folk.flying.removeAll(keepingCapacity: true)
        for m in shots where m.left > 0 {
            folk.emit(self, m.shot, m.at, m.velocity, m.harm, m.by.flatMap(identity), m.intended.flatMap(identity), m.camp, m.left, m.effect.map(effect), m.leaves)
        }
    }
}

extension Folk {
    struct Missile {
        var shot: Shot, row: Int32, generation: UInt32, at, velocity: SIMD3<Float>, harm: Float
        var by, intended: BodyID?, camp: UInt16, left: UInt16, land: (any Landing)?
        var leaves: Float = 0
    }

    func reach(_ i: Int, _ j: Int, _ f: Frame) -> Float {
        let t = errants[i].tuning, range = t.distance > 0 ? t.distance : nature(i, f.c).pointee.range
        return range * max(1, min(2, t.reach)) + min(3, max(0, f.c.height[i] - f.c.height[j]))
    }

    /// Intersection of a segment with a standing cylinder. Taking only the nearest
    /// point in plan misses falling shafts and lets fast rounds skip the near edge.
    private func entry(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ j: Int, _ c: Columns, _ extra: Float = 0) -> Float? {
        let room = shape(j, c)
        return Self.contact(a, b, at: at(j, c) + SIMD3(0, 0, room.offset), radius: room.radius + extra, height: room.height)
    }
    private func aimPoint(_ i: Int, _ c: Columns, _ fraction: Float) -> SIMD3<Float> {
        let room = shape(i, c)
        return at(i, c) + SIMD3(0, 0, room.offset + room.height * fraction)
    }
    static func contact(_ a: SIMD3<Float>, _ b: SIMD3<Float>, at pos: SIMD3<Float>, radius: Float, height: Float) -> Float? {
        let d = b - a, p = SIMD2(a.x - pos.x, a.y - pos.y), u = SIMD2(d.x, d.y)
        let r = radius + 0.015, dd = simd_length_squared(u), h = simd_dot(p, u), outside = simd_length_squared(p) - r * r
        var lo: Float = 0, hi: Float = 1
        if dd > 1e-9 { let disc = h * h - dd * outside; if disc < 0 { return nil }
            let s = disc.squareRoot(); lo = max(0, (-h - s) / dd); hi = min(1, (-h + s) / dd); if lo > hi { return nil }
        } else if outside > 0 { return nil }
        let foot = pos.z - a.z, head = foot + height + 0.025
        if abs(d.z) < 1e-6 { return foot <= 0 && head >= 0 ? lo : nil }
        let x = foot / d.z, y = head / d.z
        lo = max(lo, min(x, y)); return lo <= min(hi, max(x, y)) ? lo : nil
    }

    /// A shot checks the crowd only at release. Its actual contacts are always
    /// physical, even if a friend runs across afterwards or the shooter is mad.
    func danger(_ f: Frame, _ i: Int, _ target: Int, _ camp: UInt16, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ time: Float, _ gravity: Float, _ spread: Float, _ blast: Float) -> Int? {
        let c = f.c, t = i >= 0 ? errants[i].tuning : Tuning(), aim = SIMD2(b.x, b.y), start = SIMD2(a.x, a.y), d = aim - start
        if blast > 0 {
            if i >= 0, time > 0, t.care > 0, simd_distance(c.place[i], aim) <= blast + radius(i, c) { return i }
            if watch?.protects(b, radius: blast + spread, by: i >= 0 ? f.id(i) : nil, camp: camp) == true { return -1 }
        }
        guard t.care > 0 else { return nil }
        let far = simd_length(d), dd = max(1e-6, far * far), lift = 0.5 * gravity * time * time
        // One decision for one aimed shot. Asked anew at every step, the least
        // careless of archers would have said yes within the second.
        let roll = i >= 0 ? f.keyed.unit(i, c.generation[i], f.step / 90 &* 65536 &+ UInt64(target + 1), .turn) : 0
        // What misses flies on: look as far as it comes down, and a step behind.
        var end: Float = 1
        if blast == 0, target >= 0, far > 0.01 {
            let fall = b.z - a.z + lift, drop = max(0, a.z - c.height[target])
            let down = lift > 1e-4 ? (fall + (fall * fall + 4 * lift * drop).squareRoot()) / (2 * lift) : fall < 0 ? drop / -fall : .infinity
            end = min(1 + 3 / far, max(1, down + 0.5 / far))
        }
        var risk: Int?
        func see(_ j: Int) -> Bool {
            guard j != i, j != target, c.flags[j].contains(.alive), isThere(j, c) else { return true }
            let known = isKnown(j, c), other = known ? errants[j].camp : 0
            if areFoes(camp, other) { return true }
            let u = known ? errants[j].tuning : Tuning()
            let close = t.friend == f.id(j) || (t.kin != 0 && t.kin == u.kin)
            let value = u.importance * (close ? 3 : camp != 0 && camp == other ? 1.6 : 1)
            if t.care * value < roll { return true }
            let fraction = min(end, max(0, simd_dot(c.place[j] - start, d) / dd))
            let future = c.velocity[j] * (time * fraction), predicted = c.place[j] + future
            let margin = spread * fraction + 0.025
            let body = shape(j, c).radius
            if blast > 0, min(simd_distance(aim, predicted), simd_distance(aim, c.place[j])) < blast + body + margin { risk = j; return false }
            let s = min(end, max(0, simd_dot(predicted - start, d) / dd)), r = body + margin + 0.02
            if min(simd_distance(predicted, start + d * s), simd_distance(c.place[j], start + d * fraction)) > r { return true }
            // Over the body's width the chord is just below the parabola.
            let low = max(0, min(s, fraction) - r / max(0.01, far)), high = min(end, max(s, fraction) + r / max(0.01, far))
            func point(_ x: Float) -> SIMD3<Float> { a + (b - a) * x + SIMD3(0, 0, lift * x * (1 - x)) }
            let p = point(low), q = point(high), drift = SIMD3(future, 0)
            if entry(p, q, j, c, margin) != nil || entry(p - drift, q - drift, j, c, margin) != nil { risk = j; return false }
            return true
        }
        f.grid.near(start + d * (end / 2), far * end / 2 + blast + spread * end + 1.5, see)
        if risk == nil { for j in newcomers where !see(Int(j)) { break } }
        if risk == nil { for k in 0..<bigCount where !see(Int(big[k])) { break } }
        return risk
    }

    /// Low first. Raising the apex lengthens the flight, so lead the target anew.
    @discardableResult func fire(_ w: CrowdWorld, _ shot: Shot, from a: SIMD3<Float>, to goal: SIMD3<Float>, by id: BodyID?, harm: Float, target: BodyID? = nil, camp: UInt16 = 0, area: Float = 0, judge: Bool = false, land: (any Landing)? = nil) -> Bool {
        guard flying.count < Self.missiles else { return false }
        let f = w.frame, c = f.c, i = row(id, f) ?? -1, j = row(target, f) ?? -1, kind = Flight.of(shot)
        let side = i >= 0 ? errants[i].camp : camp, skill = i >= 0 ? max(0.2, errants[i].tuning.accuracy) : 1.5
        let distance = simd_distance(a, goal); guard distance > 1e-3 else { return false }
        let spread = judge && j >= 0 ? distance * (kind.gravity > 0 ? 0.037 : 0.026) / skill : 0
        let rand = f.keyed.bits(max(0, i), id?.generation ?? 0, f.step, .bite)
        let miss = (SIMD2(Keyed.unit(rand), Keyed.unit(rand << 24)) * 2 - 1) * spread
        let drift = j >= 0 ? c.velocity[j] : .zero, blast = max(area, shot == .fireball ? 1.2 : kind.blast)
        var obstacle = -1
        if shot == .bomb, i >= 0, simd_distance(c.place[i], SIMD2(goal.x, goal.y)) <= blast + radius(i, c) + spread { return false }
        for arc in 0..<(judge && kind.gravity > 0 ? 3 : 1) {
            let floorTime: Float = arc == 0 ? 0 : arc == 1 ? 1.16 : 1.72
            var time = max(floorTime, distance / kind.speed)
            if drift != .zero { for _ in 0..<3 { time = max(floorTime, simd_distance(a, goal + SIMD3(drift * time, 0)) / kind.speed) } }
            let b = goal + SIMD3(drift * time + miss, 0)
            if judge, let who = danger(f, i, j, side, a, b, time, kind.gravity, spread, blast) { obstacle = who; continue }
            var velocity = (b - a) / time; velocity.z += 0.5 * kind.gravity * time
            if judge && j >= 0 {
                let steps = kind.gravity == 0 ? 1 : max(2, Int(ceil(time * 7)))
                var last = a, blocked = false
                for n in 1...steps { let dt = time * Float(n) / Float(steps)
                    let next = a + velocity * dt - SIMD3<Float>(0, 0, 0.5 * kind.gravity * dt * dt)
                    if f.solids.trace(from: last, to: next) != nil { blocked = true; break }
                    cover.visit(last, next) { v, span in
                        if v.tile == nil { blocked = true }
                        else if arc == 0, kind.gravity > 0, (span.y - span.x) * simd_distance(last, next) > 0.16 { blocked = true }
                    }
                    if blocked { break }
                    last = next }
                if blocked { continue }
            }
            let life = UInt16(min(240, max(20, time / Frame.dt * 2 + 15)))
            emit(w, shot, a, velocity, harm, id, target, side, life, land, 0); return true
        }
        if i >= 0 { makeRoom(f, i, obstacle, goal) }; return false
    }

    func emit(_ w: CrowdWorld, _ shot: Shot, _ a: SIMD3<Float>, _ velocity: SIMD3<Float>, _ harm: Float, _ id: BodyID?, _ target: BodyID?, _ side: UInt16, _ life: UInt16, _ land: (any Landing)?, _ leaves: Float) {
        let c = w.frame.c
        var row: Int32 = -1, g: UInt32 = 0
        if let r = w.store.spawn(.round, at: [a.x, a.y], height: a.z) {
            let k = Int(r.index); row = Int32(k); g = r.generation; c.look[k] = UInt16(shot.rawValue) << 8
            c.flags[k].insert([.limp, .ordered]); c.yaw[k] = Life.heading([velocity.x, velocity.y]); w.life.minds[k] = Mind(); w.life.minds[k].generation = g
        }
        flying.append(Missile(shot: shot, row: row, generation: g, at: a, velocity: velocity, harm: harm, by: id, intended: target, camp: side, left: life, land: land, leaves: leaves))
    }

    private func makeRoom(_ f: Frame, _ i: Int, _ j: Int, _ goal: SIMD3<Float>) {
        let c = f.c, e = errants + i, p = c.place[i], d = SIMD2(goal.x, goal.y) - p
        guard simd_length_squared(d) > 1e-5 else { return }
        let u = simd_normalize(d); var side = SIMD2(-u.y, u.x)
        if j >= 0 ? simd_dot(side, c.place[j] - p) > 0 : i & 1 == 1 { side = -side }
        let n = nature(i, c).pointee
        if !turf.view.isClear(p, p + side * 0.6, n.element, n.climb, radius(i, c), 0) { side = -side }
        e.pointee.sidestep = side; e.pointee.aside = 8; e.pointee.blocked = min(4, e.pointee.blocked + 1)
        if j >= 0, j != i, isOwn(j, c), errants[j].camp == e.pointee.camp, errants[j].aside == 0, c.posture[j] == .standing, errants[j].errand == nil {
            errants[j].sidestep = -side; errants[j].aside = 8
        }
    }

    func loose(_ w: CrowdWorld, _ f: Frame, _ i: Int, _ j: Int) {
        let c = f.c, e = errants + i, n = nature(i, c).pointee
        guard let s = e.pointee.tuning.weapon(for: c.kind[i]) else { return }
        let a = aimPoint(i, c, 0.78), b = aimPoint(j, c, 0.55)
        if fire(w, s, from: a, to: b, by: f.id(i), harm: 0.1 * e.pointee.tuning.strength, target: f.id(j), judge: true) {
            e.pointee.cooldown = max(n.beat, 30); e.pointee.blocked = 0; e.pointee.screened = nil
        } else if let foe = e.pointee.foe { e.pointee.screened = foe; e.pointee.foe = nil }
    }

    func fly(_ w: CrowdWorld, _ f: Frame) {
        let c = f.c, dt = Frame.dt; var k = 0
        while k < flying.count {
            var m = flying[k]; let kind = Flight.of(m.shot), shooter = row(m.by, f) ?? -1
            let from = m.at, delta = m.velocity * dt - SIMD3<Float>(0, 0, 0.5 * kind.gravity * dt * dt), to = from + delta
            m.velocity.z -= kind.gravity * dt; m.left -= 1
            let wall = f.solids.trace(from: from, to: to), way = delta / max(1e-6, simd_length(delta))
            var end = wall.map { simd_distance(from, $0.point) / max(1e-6, simd_length(delta)) } ?? 1.001, met = -1
            func test(_ j: Int) {
                guard j != shooter, c.flags[j].contains(.alive), isThere(j, c), let s = entry(from, to, j, c), s < end else { return }
                end = s; met = j
            }
            let mid = (from + to) * 0.5
            f.grid.near([mid.x, mid.y], simd_length(delta) * 0.5 + 0.95) { j in test(j); return true }
            for n in 0..<bigCount { test(Int(big[n])) }
            m.at = from + delta * min(1, end)
            // Branches brake light missiles by the length actually crossed. Keep
            // the same resistance draw across steps, even on a grazing contact.
            var caught: InstanceID?, brush: Float = 0, tinder: Int?
            let length = simd_distance(from, m.at), segment = min(1, end)
            cover.visit(from, m.at) { volume, span in
                var contact = span.x
                if let tree = volume.tile {
                    if m.shot == .fireball { tinder = tree }
                    let drag: Float = switch m.shot { case .arrow, .web, .snowball, .nut, .fireball: 1; case .bolt, .bullet: 0.3; default: 0 }
                    if drag == 0 { return }
                    let depth = (span.y - span.x) * length * drag
                    let seed = UInt64(m.generation) &* 7919 &+ UInt64(bitPattern: Int64(m.row)) &* 104729
                    let limit: Float = 0.09 + Float(seed % 1024) * 0.0007
                    if m.leaves + brush + depth < limit { brush += depth; return }
                    contact += max(0, limit - m.leaves - brush) / max(1e-5, length * drag)
                }
                if contact * segment < end { end = contact * segment; caught = volume.id; met = -1 }
            }
            if let tinder { watch?.kindle(tinder) }
            if caught != nil { m.at = from + delta * end }
            if brush > 0 { m.leaves += brush; m.velocity *= max(0.45, 1 - brush * 0.65) }
            let done = caught != nil || met >= 0 || wall != nil || m.left == 0 || m.at.z < -40
            if m.row >= 0, c.generation[Int(m.row)] == m.generation, c.flags[Int(m.row)].contains(.alive) {
                let i = Int(m.row), shaft = m.shot == .arrow || m.shot == .spear
                let rests = shaft && (wall != nil || caught != nil) && met < 0
                let centre = rests ? m.at - way * (m.shot == .arrow ? 0.17 : 0.34) : m.at
                c.place[i] = [centre.x, centre.y]; c.height[i] = centre.z; c.velocity[i] = rests ? .zero : [m.velocity.x, m.velocity.y]
                if shaft {
                    let pitch = atan2(way.z, simd_length(SIMD2(way.x, way.y)))
                    let frame = max(0, min(8, Int((pitch * 9 / Float.pi).rounded()) + 4))
                    c.stride[i] = UInt16((2 * frame + 1) * 65536 / 18)
                } else { c.stride[i] &+= 2600 }
                if done { let id = BodyID(index: UInt32(i), generation: m.generation)
                    if rests { embedded.append((id, f.step + 48)) } else { w.store.remove(id) } }
            }
            guard done else { flying[k] = m; k += 1; continue }
            flying.swapAt(k, flying.count - 1); flying.removeLast()
            guard caught != nil || met >= 0 || wall != nil else { continue }
            let material: VoxelEngine.Material? = caught != nil ? .wood : wall?.material
            let stuff: Stuff = switch met >= 0 ? nil : material { case .wood?: .wood; case .metal?: .metal; case .glass?: .glass; default: met >= 0 || wall?.instance == nil ? .soil : .stone }
            w.note(.impact(at: m.at, normal: caught != nil || met >= 0 ? -way : wall!.normal, along: way, stuff: stuff))
            let victim = met >= 0 ? f.id(met) : nil
            m.land?.callAsFunction(victim, m.at, met >= 0 ? nil : (caught ?? wall?.instance))
            func hit(_ j: Int, _ share: Float) {
                if (m.shot != .bomb || m.land == nil), f.id(j) != m.intended, !areFoes(m.camp, isKnown(j, c) ? errants[j].camp : 0) { watch?.stray(f.id(j), by: m.by, camp: m.camp, at: m.at) }
                guard m.harm > 0 else { return }
                w.wound(j, m.harm * share, way * 0.5, kind.cause, by: m.by, at: m.at, dealt: true); guard c.posture[j] != .dead else { return }
                if kind.holds > 0, mass(j, c) < 20 { w.become(j); let e = fresh(j, c); e.pointee.shut = max(e.pointee.shut, kind.holds) }
                if kind.lift > 0, mass(j, c) < 5 { w.launch(f.id(j), [0, 0, kind.lift]) }
            }
            if met >= 0 { hit(met, 1) }
            if kind.blast > 0, m.harm > 0 {
                f.grid.near([m.at.x, m.at.y], kind.blast) { j in
                    if j != met, c.flags[j].contains(.alive), isThere(j, c), simd_distance(c.place[j], [m.at.x, m.at.y]) < kind.blast, abs(c.height[j] - m.at.z) < 1,
                       f.solids.trace(from: m.at - way * 0.01, to: aimPoint(j, c, 0.5)) == nil { hit(j, 0.5) }; return true
                }
            }
        }
    }
}

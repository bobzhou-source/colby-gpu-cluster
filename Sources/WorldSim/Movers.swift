import simd
import VoxelEngine

/// Something solid that goes where the app says: a car, a truck, a boat, a helicopter, a giant's foot. It is drawn in the same place, so what is seen and
/// what people bump into are one.
public struct Mover: Sendable, Equatable {
    /// `foot` is a kaiju's, `paw` the golem's, who hurts nobody of the city. For both `isStill` means: on the ground.
    public enum Kind: UInt8, Sendable { case car, truck, boat, aircraft, foot, paw }
    public var id: InstanceID, kind: Kind, isStill: Bool
    /// The middle of its underside, where it points, half its length and width, and how tall it is.
    public var at: SIMD3<Float>, heading: SIMD2<Float>, half: SIMD2<Float>, tall: Float
    public init(id: InstanceID, kind: Kind, at: SIMD3<Float>, heading: SIMD2<Float>, half: SIMD2<Float>, tall: Float, isStill: Bool = false) {
        (self.id, self.kind, self.at, self.heading, self.half, self.tall, self.isStill) = (id, kind, at, heading, half, tall, isStill) }
}

/// What a fight has left on a car. The app draws it into the car itself.
public struct CarWear: Sendable, Hashable {
    public var left = PaneLook.whole, right = PaneLook.whole
    /// How battered, 0 to 3; a door torn off, 1 left, 2 right; smoke from the hood, 1, or fire, 2.
    public var dents: UInt8 = 0, door: UInt8 = 0, smoke: UInt8 = 0
    public var isFlat = false, isDark = false, isTipped = false, alarm = false
    /// How far it has jerked along its own way, and how it leans on its springs, along and across.
    public var lurch: Float = 0, rock = SIMD2<Float>.zero
    public init() {}
    /// Everything that changes the model.
    public var isWhole: Bool { var w = self; (w.lurch, w.rock, w.alarm) = (0, .zero, false); return w == CarWear() }
    subscript(side: Int) -> PaneLook { get { side == 0 ? left : right } set { if side == 0 { left = newValue } else { right = newValue } } }
}
/// What drivers have to know about the people: where somebody stands in the way of a car, and how the cars look that were fought over.
public struct RoadNews: Sendable, Equatable {
    /// `honks`: whose driver leans on the horn right now.
    public var stops: [SIMD2<Float>] = [], honks: [SIMD2<Float>] = [], cars: [InstanceID: CarWear] = [:]
    public init() {}
}

final class Movers {
    static let most = 1024
    /// Cells of the grid that finds them, how far round a hull one is listed, and what a step longer than this is: a jump, not a journey.
    static let cell: Float = 4, margin: Float = 0.6, jump: Float = 3
    /// How far ahead of its nose a driver looks, and how much wider than the car.
    static let look: Float = 4, berth: Float = 0.3
    /// So many of the infected at a car hold it; so many tip it over when nobody is left in it.
    static let holding: Int32 = 3, tipping: Int32 = 9
    /// Steps without any of them before the driver goes on, and before a car that was left is towed or repaired.
    static let clear: Int32 = 90, mended: Int32 = 1800
    /// Steps a driver waits for people who stand about on the road before they are asked to move, louder and louder.
    static let patience: Int32 = 120
    /// The same for a car that had been standing anyway, at a light or behind another. Whether it could go on now only shows once nobody is in front.
    static let doubt: Int32 = 900
    /// So close beside somebody a driver creeps past who has waited. Between his car and a wall nobody can get further away.
    static let squeeze: Float = 0.16
    /// Blows until each kind of damage. Fists alone.
    static let dented: Int32 = 160, dark: Int32 = 220, flat: Int32 = 420, smoking: Int32 = 700, burning: Int32 = 1600
    /// Below this height the wind of a rotor reaches the ground.
    static let wash: Float = 4
    /// Faster than this it runs people over.
    static let deadly: Float = 0.8

    struct Rider { var row: Int32 = -1, generation: UInt32 = 0, clock: Int32 = 0, from = SIMD3<Float>.zero }
    struct Body {
        var id: InstanceID = 0, kind = Mover.Kind.car, isStill = false, landed = false
        /// `road`: where the app has it. `at`: with the jerks of a driver who tries to get away.
        var road = SIMD3<Float>.zero, at = SIMD3<Float>.zero, heading = SIMD2<Float>(1, 0), half = SIMD2<Float>.zero, tall: Float = 0
        var to = SIMD3<Float>.zero, toward = SIMD2<Float>(1, 0), left: Int32 = 0, velocity = SIMD2<Float>.zero
        // The fight. `aboard`: people in it who are not out yet; they are residents and counted at home until then. `out`: how many got out.
        var aboard: Int32 = 0, out: Int32 = 0, blows: Int32 = 0, horde: Int32 = 0, fists: Int32 = 0, held: Int32 = 0, quiet: Int32 = 0, tired: Int32 = 0
        var wear = CarWear(), riders = (Rider(), Rider())
        var stop = SIMD2<Float>.zero, isBlocked = false, waited: Int32 = 0
        /// Steps it still has its lane to itself, because it has waited long enough.
        var way: Int32 = 0
        /// On its way, not standing about for reasons of its own: only then a driver soon minds that people pass in front.
        var wants = false, idle: Int32 = 0
        /// Whoever hid in this parked car. At home on paper, like everybody who sits in one.
        var guest: Int32 = -1, guestSerial: UInt32 = 0
        var honks: Bool { isCar && !isStill && (held > 0 && aboard > 0 && out == 0 ? held % 75 < 24 : isPatient && (waited + way) % 90 < 12) }
        var isCar: Bool { kind == .car || kind == .truck }
        /// Its driver has waited long enough for people in front: they make way now.
        var isPatient: Bool { isCar && !isStill && held == 0 && way > 0 }
        var isFoot: Bool { kind == .foot || kind == .paw }
        /// In the way of people right now.
        var isThere: Bool { !isFoot || isStill }
        @inline(__always) func local(_ p: SIMD2<Float>) -> SIMD2<Float> { let d = p - SIMD2(at.x, at.y); return [d.x * heading.x + d.y * heading.y, d.y * heading.x - d.x * heading.y] }
        @inline(__always) func world(_ l: SIMD2<Float>) -> SIMD2<Float> { SIMD2(at.x + heading.x * l.x - heading.y * l.y, at.y + heading.y * l.x + heading.x * l.y) }
        @inline(__always) func turned(_ l: SIMD2<Float>) -> SIMD2<Float> { SIMD2(heading.x * l.x - heading.y * l.y, heading.y * l.x + heading.x * l.y) }
        /// A body standing at height `z` is beside it, not on it or under it.
        @inline(__always) func meets(_ z: Float) -> Bool { z < at.z + tall - 0.05 && z + 0.6 > at.z }
    }

    /// What a step reads. Plain memory, so any thread may.
    struct View: @unchecked Sendable {
        let bodies: UnsafeMutablePointer<Body>, count: Int, starts: UnsafeMutablePointer<UInt16>, members: UnsafeMutablePointer<UInt16>, low: SIMD2<Float>, width, depth: Int

        @inline(__always) private func column(_ x: Float) -> Int { min(width - 1, max(0, Int(x * (1 / Movers.cell)))) }
        @inline(__always) private func line(_ y: Float) -> Int { min(depth - 1, max(0, Int(y * (1 / Movers.cell)))) }
        @inline(__always) func near(_ p: SIMD2<Float>, _ visit: (Int) -> Void) {
            guard count > 0 else { return }
            let q = p - low, c = line(q.y) * width + column(q.x)
            for k in Int(starts[c])..<Int(starts[c + 1]) { visit(Int(members[k])) }
        }

        /// Whoever walks up to one goes round it.
        @inline(__always) func round(_ p: SIMD2<Float>, _ z: Float, _ want: SIMD2<Float>, _ odd: Bool) -> SIMD2<Float> {
            var way = want
            near(p) { k in let b = bodies[k]; guard b.isThere, b.meets(z) else { return }
                let l = b.local(p), over = simd_abs(l) - b.half; guard over.x < 0.4, over.y < 0.4 else { return }
                let u = SIMD2(way.x * b.heading.x + way.y * b.heading.y, way.y * b.heading.x - way.x * b.heading.y)
                // The face it stands at, and the way along that face.
                let end = over.x > over.y, n: Float = (end ? l.x : l.y) < 0 ? -1 : 1, into = (end ? u.x : u.y) * n; guard into < 0 else { return }
                let far = simd_length(u), slide = end ? u.y : u.x, at = end ? l.y : l.x
                let s: Float = abs(slide) > 0.25 * far ? (slide < 0 ? -1 : 1) : abs(at) > 0.1 ? (at < 0 ? -1 : 1) : odd ? 1 : -1
                let t = SIMD2(end ? 0.15 * n : s, end ? s : 0.15 * n) * far
                way = b.turned(t) }
            return way
        }

        /// The lane ahead of a driver who has waited long enough: whoever is in it steps out, across it if that is where they were going, and whoever is about to step in stays at its edge. Nil when `p` has nothing to do with one.
        @inline(__always) func aside(_ p: SIMD2<Float>, _ z: Float, _ r: Float, _ want: SIMD2<Float>) -> (way: SIMD2<Float>, isIn: Bool)? {
            var found: (way: SIMD2<Float>, isIn: Bool)?
            near(p) { k in let b = bodies[k]; guard b.isPatient, found == nil, b.meets(z) else { return }
                let l = b.local(p), far = l.x - b.half.x, over = abs(l.y) - b.half.y - Movers.berth - 0.05; guard far > -Movers.berth, far < Movers.look, over < r + 0.2 else { return }
                let u = SIMD2(simd_dot(want, b.heading), want.y * b.heading.x - want.x * b.heading.y)
                // Out by the nearer side: if everyone still crossed, a stream of people would never let the car through.
                if over < 0 { found = (b.turned([0, l.y < 0 ? -1 : 1]), true) }
                else if u.y * l.y < 0 { found = (abs(u.x) > 0.3 ? b.turned([u.x < 0 ? -1 : 1, 0]) : .zero, false) } }
            return found
        }

        /// Whether another hull than `but` stands on `p`.
        func covers(_ p: SIMD2<Float>, _ z: Float, but: Int) -> Bool { var found = false
            near(p) { k in guard k != but, !found else { return }; let b = bodies[k]; guard b.isThere, b.meets(z) else { return }
                let l = b.local(p); found = b.isFoot ? simd_length(l) < b.half.x : abs(l.x) < b.half.x && abs(l.y) < b.half.y }
            return found }

        /// A free place beside every hull for somebody at `p`, or nil when `p` already is one. Never into a wall: then the next side is tried.
        @inline(__always) func out(_ p: SIMD2<Float>, _ z: Float, _ r: Float, _ ground: Footing.View) -> SIMD2<Float>? {
            // Asked twice a step for everybody, and nearly always there is nothing about.
            guard count > 0 else { return nil }
            let at = p - low, c = line(at.y) * width + column(at.x)
            return starts[c + 1] > starts[c] ? pushed(p, z, r, ground) : nil
        }
        private func pushed(_ p: SIMD2<Float>, _ z: Float, _ r: Float, _ ground: Footing.View) -> SIMD2<Float>? {
            var q = p, moved = false
            for _ in 0..<2 { var again = false
                near(q) { k in let b = bodies[k]; guard b.isThere, b.meets(z) else { return }
                    let l = b.local(q)
                    if b.isFoot { let d = simd_length(l), far = b.half.x + r; if d < far { q = SIMD2(b.at.x, b.at.y) + (d > 0.01 ? b.turned(l / d) : [1, 0]) * (far + 0.002); moved = true; again = true }; return }
                    let in_ = b.half + r - simd_abs(l); guard in_.x > 0, in_.y > 0 else { return }
                    let sx: Float = l.x < 0 ? -1 : 1, sy: Float = l.y < 0 ? -1 : 1, x = b.half.x + r + 0.002, y = b.half.y + r + 0.002
                    let ways = in_.x < in_.y ? (SIMD2(sx * x, l.y), SIMD2(l.x, sy * y), SIMD2(l.x, -sy * y), SIMD2(-sx * x, l.y)) : (SIMD2(l.x, sy * y), SIMD2(sx * x, l.y), SIMD2(l.x, -sy * y), SIMD2(-sx * x, l.y))
                    @inline(__always) func fits(_ m: SIMD2<Float>, _ room: Float = Frame.bare) -> Bool { let a = b.world(m); guard ground.clearance(a, z).d >= room, !covers(a, z, but: k) else { return false }; q = a; return true }
                    // Between walls there is only the road behind it, or else ahead of it.
                    let back: Float = simd_dot(b.velocity, b.heading) > 0 ? -x : x
                    guard fits(ways.0) || fits(ways.1) || fits(ways.2) || fits(ways.3) || fits([back, 0]) || fits([-back, 0])
                        // Hemmed in by a turning truck: round its corner, or else flat against its side.
                        || fits([sx * x, sy * y]) || fits([-sx * x, sy * y]) || fits([sx * x, -sy * y]) || fits([-sx * x, -sy * y])
                        || fits([l.x, sy * (b.half.y + 0.002)], 0) || fits([sx * (b.half.x + 0.002), l.y], 0) else { return }
                    moved = true; again = true }
                if !again { break } }
            return moved ? q : nil
        }

        /// The first hull a line meets, from 0 to 1 along it. `isGlass`: above the doors of a car, where there is only a window.
        func trace(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> (t: Float, normal: SIMD3<Float>, body: Int, isGlass: Bool)? {
            guard count > 0 else { return nil }
            let p = SIMD2(a.x, a.y) - low, q = SIMD2(b.x, b.y) - low, d = b - a; var best: (t: Float, normal: SIMD3<Float>, body: Int, isGlass: Bool)?
            let y0 = line(min(p.y, q.y)), y1 = line(max(p.y, q.y)), steep = abs(q.y - p.y) > 1e-5 ? (q.x - p.x) / (q.y - p.y) : 0
            for y in y0...y1 {
                var u = min(p.x, q.x), v = max(p.x, q.x)
                if steep != 0 { let e = p.x + (Float(y) * Movers.cell - p.y) * steep, g = e + Movers.cell * steep; u = max(u, min(e, g)); v = min(v, max(e, g)) }
                let x0 = column(u), x1 = column(v); guard x0 <= x1 else { continue }
                for k in Int(starts[y * width + x0])..<Int(starts[y * width + x1 + 1]) { let j = Int(members[k]), m = bodies[j]
                    guard m.isThere else { continue }
                    let l = m.local(SIMD2(a.x, a.y)), o = SIMD3(l.x, l.y, a.z - m.at.z), w = SIMD3(d.x * m.heading.x + d.y * m.heading.y, d.y * m.heading.x - d.x * m.heading.y, d.z)
                    let lo = SIMD3(-m.half.x, -m.half.y, 0), hi = SIMD3(m.half.x, m.half.y, m.tall); var t0: Float = 0, t1: Float = best?.t ?? 1, axis = -1, misses = false
                    for i in 0..<3 {
                        if abs(w[i]) < 1e-7 { if o[i] < lo[i] || o[i] > hi[i] { misses = true }; continue }
                        var s = (lo[i] - o[i]) / w[i], e = (hi[i] - o[i]) / w[i]; if s > e { swap(&s, &e) }
                        if s > t0 { t0 = s; axis = i }; t1 = min(t1, e)
                    }
                    guard !misses, t0 < t1, axis >= 0 else { continue }     // From inside it nothing is in the way.
                    let n: Float = w[axis] > 0 ? -1 : 1, flat = axis == 2 ? SIMD2<Float>.zero : m.turned(axis == 0 ? [n, 0] : [0, n])
                    best = (t0, SIMD3(flat.x, flat.y, axis == 2 ? n : 0), j, m.kind == .car && o.z + w.z * t0 > m.tall * Movers.belt && axis != 2) }
            }
            return best
        }
        func hides(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool { trace(a, b).map { !$0.isGlass } ?? false }
    }
    /// Where the windows of a car begin, as a share of its height.
    static let belt: Float = 0.56

    private(set) var bodies: UnsafeMutablePointer<Body>, count = 0
    private var spare: UnsafeMutablePointer<Body>
    private let starts: UnsafeMutablePointer<UInt16>, members: UnsafeMutablePointer<UInt16>, low: SIMD2<Float>, width, depth: Int
    private static let listed = 16_000
    private var isMoving = false, hasKaiju = false
    struct Tally: Equatable { var ranOver = 0, crushed = 0, stopped = 0, held = 0, fled = 0, hid = 0, tipped = 0, mended = 0 }
    private(set) var tally = Tally()

    init(low: SIMD2<Float>, high: SIMD2<Float>) {
        self.low = low; let n = (high - low) / Self.cell; width = max(1, Int(n.x.rounded(.up))); depth = max(1, Int(n.y.rounded(.up)))
        bodies = .allocate(capacity: Self.most); bodies.initialize(repeating: Body(), count: Self.most); spare = .allocate(capacity: Self.most); spare.initialize(repeating: Body(), count: Self.most)
        starts = .allocate(capacity: width * depth + 1); starts.initialize(repeating: 0, count: width * depth + 1); members = .allocate(capacity: Self.listed); members.initialize(repeating: 0, count: Self.listed)
    }
    deinit { bodies.deallocate(); spare.deallocate(); starts.deallocate(); members.deallocate() }
    var bytes: Int { 2 * Self.most * MemoryLayout<Body>.stride + (width * depth + 1 + Self.listed) * 2 }
    var view: View { View(bodies: bodies, count: count, starts: starts, members: members, low: low, width: width, depth: depth) }

    /// Where one is now, by its number.
    func index(_ id: InstanceID) -> Int? { var a = 0, b = count
        while a < b { let m = (a + b) / 2; if bodies[m].id < id { a = m + 1 } else { b = m } }
        return a < count && bodies[a].id == id ? a : nil }

    // MARK: Where they are

    /// `list` in the order of its numbers. They get there `steps` steps from now.
    func tell(_ list: [Mover], steps: Int) {
        var i = 0, n = 0; let left = Int32(max(1, steps)); hasKaiju = false
        for m in list { guard n < Self.most else { break }
            while i < count, bodies[i].id < m.id { i += 1 }
            var b = Body(); let known = i < count && bodies[i].id == m.id
            if known { b = bodies[i] }
            if m.kind == .foot { hasKaiju = true }
            b.id = m.id; b.kind = m.kind; b.half = m.half; b.tall = m.tall
            if m.kind == .foot || m.kind == .paw { b.landed = b.landed || known && !b.isStill && m.isStill }
            else if !known || b.isStill && !m.isStill && b.out == 0 && b.aboard == 0 { b.aboard = m.isStill || !b.isCar ? 0 : 1 + Int32(Keyed.mix(m.id) & 1) }
            b.isStill = m.isStill
            if b.wear.isTipped { b.half.y = m.tall / 2; b.tall = m.half.y * 2 } // on its side
            if known, simd_distance(b.road, m.at) < max(Self.jump, 2 * Float(steps)) { b.to = m.at; b.toward = m.heading; b.left = left }
            else { b.road = m.at; b.to = m.at; b.heading = m.heading; b.toward = m.heading; b.left = 0; b.velocity = .zero; b.at = m.at }
            spare[n] = b; n += 1
        }
        swap(&bodies, &spare); count = n; isMoving = true
    }

    /// One step on their way.
    func advance() {
        guard isMoving else { return }
        isMoving = false
        for k in 0..<count {
            let was = bodies[k].at
            if bodies[k].left > 0 { let part = 1 / Float(bodies[k].left)
                bodies[k].road += (bodies[k].to - bodies[k].road) * part
                let h = bodies[k].heading + (bodies[k].toward - bodies[k].heading) * part, l = simd_length(h); bodies[k].heading = l > 0.1 ? h / l : bodies[k].toward
                bodies[k].left -= 1 }
            let j = bodies[k].heading * bodies[k].wear.lurch; bodies[k].at = bodies[k].road + SIMD3(j.x, j.y, 0)
            let d = bodies[k].at - was; bodies[k].velocity = SIMD2(d.x, d.y) / Frame.dt
            if d != .zero || bodies[k].left > 0 { isMoving = true }
        }
        list()
    }
    private func list() {
        let n = width * depth; starts.update(repeating: 0, count: n + 1)
        @inline(__always) func each(_ b: Body, _ visit: (Int) -> Void) {
            // Of a driver who has waited long enough, the lane ahead too.
            let ahead = b.isPatient ? Self.look / 2 : 0
            let r = simd_abs(b.heading) * (b.half.x + ahead) + SIMD2(abs(b.heading.y), abs(b.heading.x)) * b.half.y + Self.margin + (ahead > 0 ? Self.berth : 0), p = SIMD2(b.at.x, b.at.y) + b.heading * ahead - low
            let x0 = min(width - 1, max(0, Int((p.x - r.x) / Self.cell))), x1 = min(width - 1, max(0, Int((p.x + r.x) / Self.cell))), y0 = min(depth - 1, max(0, Int((p.y - r.y) / Self.cell))), y1 = min(depth - 1, max(0, Int((p.y + r.y) / Self.cell)))
            for y in y0...y1 { for x in x0...x1 { visit(y * width + x) } } }
        for k in 0..<count { each(bodies[k]) { starts[$0 + 1] += 1 } }
        for c in 0..<n { starts[c + 1] += starts[c] }
        let all = starts[n]
        guard Int(all) <= Self.listed else { starts.update(repeating: 0, count: n + 1); assertionFailure("too many movers"); return }
        for k in stride(from: count - 1, through: 0, by: -1) { each(bodies[k]) { c in starts[c + 1] -= 1; members[Int(starts[c + 1])] = UInt16(k) } }
        // Filled from the back, every start slid down by its own cell: put them right again.
        for c in 0..<n { starts[c] = starts[c + 1] }
        starts[n] = all
    }

    /// They take room, so the crowd parts for them by its own law, for one on its way sooner than for one that waits.
    func shadow(_ d: DensityField.View, _ ground: Footing.View) {
        for k in 0..<count { let b = bodies[k]; if b.kind == .aircraft, !b.isStill, aloft(b, ground) > Self.wash { continue }
            guard !b.isStill || b.isFoot, b.isThere, b.kind != .boat else { continue }
            let urge: Float = b.isPatient ? 3 : 0, ahead = b.isFoot ? 0 : min(4, 1 + simd_length(b.velocity) + urge), lo = SIMD2(-b.half.x - 0.2, -b.half.y - 0.2), hi = SIMD2(b.half.x + 0.2 + ahead, b.half.y + 0.2)
            let middle = b.world((lo + hi) / 2), r = simd_abs(b.heading) * (hi.x - lo.x) / 2 + SIMD2(abs(b.heading.y), abs(b.heading.x)) * (hi.y - lo.y) / 2
            let a = simd_clamp(simd_int((middle - r - d.low) / Footing.cell), .zero, SIMD2(Int32(d.width - 1), Int32(d.depth - 1))), e = simd_clamp(simd_int((middle + r - d.low) / Footing.cell), .zero, SIMD2(Int32(d.width - 1), Int32(d.depth - 1)))
            for y in Int(a.y)...Int(e.y) { for x in Int(a.x)...Int(e.x) { let l = b.local(d.low + (SIMD2(Float(x), Float(y)) + 0.5) * Footing.cell)
                guard l.x > lo.x, l.x < hi.x, l.y > lo.y, l.y < hi.y else { continue }
                let s: Float = (4 + 2 * urge) * (l.x > b.half.x + 0.2 ? 1 - (l.x - b.half.x) / (ahead + 0.4) : 1)
                d.cells[y * d.width + x] += SIMD4(s, s * b.velocity.x, s * b.velocity.y, 0) } } }
    }

    /// How high above the ground it hovers.
    private func aloft(_ b: Body, _ ground: Footing.View) -> Float { let n = ground.node(ground.cellOf([b.at.x, b.at.y]), b.at.z); return n < 0 ? .infinity : b.at.z - Float(ground.z[n]) }

    /// The leg of the kaiju nearest to `p`, as high up as a soldier would aim. The golem is on their side.
    func leg(near p: SIMD2<Float>, within r: Float) -> SIMD3<Float>? {
        guard hasKaiju else { return nil }
        var best: SIMD3<Float>?, near = r
        for k in 0..<count where bodies[k].kind == .foot { let b = bodies[k], d = simd_distance(SIMD2(b.at.x, b.at.y), p); if d < near { near = d; best = b.at + [0, 0, b.tall * 0.7] } }
        return best }

    // MARK: What they do to people

    /// Whoever is under a foot is crushed, and a car that does not stop runs the infected over. On the calling thread, before anybody moves.
    func strike(_ f: Frame, _ w: CrowdWorld) {
        let c = f.c, life = w.life
        for k in 0..<count { let b = bodies[k]
            if b.isFoot { guard b.landed else { continue }
                bodies[k].landed = false; let p = SIMD2(b.at.x, b.at.y), gentle = b.kind == .paw
                f.grid.near(p, b.half.x + 0.3) { j in
                    guard f.traits[Int(c.kind[j].rawValue)].mass < 100, c.posture[j] != .dead, c.posture[j] != .working, abs(c.height[j] - b.at.z) < 1, simd_distance(c.place[j], p) < b.half.x + 0.1, !gentle || life.side(f, j) == 1 else { return true }
                    life.hurt(f, w, j, 260, push: .zero, .crush); tally.crushed += 1; return true }
                if gentle { w.impulse(at: b.at, radius: 2.5, strength: 1.5) } else { life.blast(w, at: b.at, radius: 7, strength: 8) }
                continue }
            if b.kind == .aircraft, !b.isStill, aloft(b, f.ground) < Self.wash { f.grid.near(SIMD2(b.at.x, b.at.y), b.half.x * 1.5) { j in // Loose bits fly from under it.
                guard c.kind[j] == .debris, c.flags[j].isDisjoint(with: [.limp, .airborne]) else { return true }
                let d = c.place[j] - SIMD2(b.at.x, b.at.y), l = simd_length(d); guard l > 0.05, l < b.half.x * 1.5 else { return true }
                life.launch(f, j, d / l * 1.2 * f.traits[Int(c.kind[j].rawValue)].mass, 0.5); return true } }
            guard b.isCar else { continue }
            let pace = simd_dot(b.velocity, b.heading), fast = abs(pace); guard fast > Self.deadly, life.tally.horde > 0 else { continue }
            let nose = b.world([pace > 0 ? b.half.x : -b.half.x, 0]), way = b.heading * (pace > 0 ? 1 : -1)
            f.grid.near(nose, b.half.y + 0.3) { j in
                guard life.side(f, j) == 1, f.traits[Int(c.kind[j].rawValue)].mass < 100, c.posture[j] != .dead, c.flags[j].isDisjoint(with: [.limp, .airborne]), b.meets(c.height[j]) else { return true }
                let l = b.local(c.place[j]); guard abs(l.y) < b.half.y + 0.1, l.x * (pace > 0 ? 1 : -1) > 0, abs(l.x) < b.half.x + 0.2 + fast * Frame.dt else { return true }
                tally.ranOver += 1; let aside = SIMD2(-b.heading.y, b.heading.x) * (l.y < 0 ? -0.5 : 0.5)
                life.hurt(f, w, j, Int(min(260, 60 * fast)), push: way * fast, .crush); life.launch(f, j, (way + aside) * min(5, fast + 0.6), min(2.4, 0.5 * fast))
                return true }
        }
    }

    // MARK: A car in the horde

    /// After the fight of this step: what stands in the way of each car, who is at it, and what that does to it.
    func tend(_ f: Frame, _ w: CrowdWorld) {
        let horde = w.life.tally.horde > 0
        for k in 0..<count where bodies[k].isCar {
            if (UInt64(k) &+ f.step) & 3 == 0 { watch(f, w, k, horde) }
            if bodies[k].held > 0 || bodies[k].blows > 0 || bodies[k].out > 0 || bodies[k].guest >= 0 { suffer(f, w, k) }
        }
    }

    private func watch(_ f: Frame, _ w: CrowdWorld, _ k: Int, _ horde: Bool) {
        let c = f.c, b = bodies[k], life = w.life; bodies[k].isBlocked = false
        defer { if bodies[k].isPatient != b.isPatient { isMoving = true } }
        if !b.isStill {
            // Whoever is in the way, or will have stepped into it in half a second.
            // A driver who has waited long enough creeps up: he only looks as far as he needs to stop.
            let reach = b.isPatient ? min(Self.look, 1 + simd_length(b.velocity)) : Self.look
            var near = reach
            f.grid.near(b.world([b.half.x + Self.look / 2, 0]), Self.look / 2 + b.half.y + Self.berth) { j in
                guard c.flags[j].contains(.alive), b.meets(c.height[j]), life.minds[j].act != .mount else { return true }
                let l = b.local(c.place[j]), m = b.local(c.place[j] + c.velocity[j] * 0.5), wide = b.half.y + (b.isPatient ? Self.squeeze : Self.berth)
                guard min(abs(l.y), abs(m.y)) < wide || l.y * m.y < 0 else { return true }
                let far = l.x - b.half.x
                // Whoever is just walking out of the lane is out of it before the car is there.
                if far > 1 + simd_length(b.velocity), l.y * m.y > 0, abs(m.y) >= wide { return true }
                if far > -0.3, far < near { near = far; bodies[k].stop = c.place[j]; bodies[k].isBlocked = true }
                // Whoever stands about there hears the horn and goes on their way.
                if far > -0.3, far < Self.look, b.isPatient, c.kind[j] == .civilian, c.flags[j].contains(.lingering) { c.timer[j] = 0 }
                return true }
            if bodies[k].isBlocked, !b.isBlocked { tally.stopped += 1 }
            if simd_length(b.velocity) > 0.1 { bodies[k].wants = true; bodies[k].idle = 0 } else if !bodies[k].isBlocked { bodies[k].idle = min(60, b.idle + 4); if bodies[k].idle == 60 { bodies[k].wants = false } }
            bodies[k].waited = bodies[k].isBlocked && b.held == 0 && simd_length(b.velocity) < 0.1 ? min(9_000, b.waited + 4) : 0
            bodies[k].way = bodies[k].waited > (bodies[k].wants ? Self.patience : Self.doubt) ? Self.patience : max(0, b.way - 4)
        }
        guard horde else { bodies[k].horde = 0; return }
        if b.isStill, b.aboard == 0, b.out == 0, b.wear.isWhole { shelter(f, w, k) }
        var n: Int32 = 0
        f.grid.near(SIMD2(b.at.x, b.at.y), b.half.x + 0.7) { j in
            guard life.side(f, j) == 1, c.posture[j] != .dead, abs(c.height[j] - b.at.z) < 1.2, f.traits[Int(c.kind[j].rawValue)].mass < 100 else { return true }
            let o = simd_abs(b.local(c.place[j])) - b.half; if o.x < 0.7, o.y < 0.7 { n += 1 }
            return true }
        bodies[k].horde = n
        if b.held == 0, !b.isStill || b.aboard > 0, n >= Self.holding, simd_length(b.velocity) < Self.deadly { bodies[k].held = 1; tally.held += 1 }
    }

    private func suffer(_ f: Frame, _ w: CrowdWorld, _ k: Int) {
        var b = bodies[k]; defer { bodies[k] = b; if b.wear.lurch != 0 { isMoving = true } }
        b.quiet = b.horde > 0 || b.fists > 0 ? 0 : b.quiet + 1
        if b.held > 0 { b.held += 1 }
        b.blows += b.fists
        let luck = Keyed.mix(b.id)
        b.wear.dents = UInt8(min(3, b.blows / Self.dented)); b.wear.isDark = b.blows > Self.dark; b.wear.isFlat = b.blows > Self.flat
        b.wear.smoke = b.blows > Self.burning && luck % 5 == 0 ? 2 : b.blows > Self.smoking ? 1 : 0
        b.wear.alarm = b.fists > 0 && b.blows > 40 && f.step / 12 & 1 == 0
        // It gives on its springs under the hands.
        let push = min(1, Float(b.fists + (b.riders.0.row >= 0 ? 2 : 0) + (b.riders.1.row >= 0 ? 2 : 0)) / 6), t = Float(f.step % 4096)
        b.wear.rock = b.wear.isTipped ? .zero : SIMD2(sin(t * 0.37), sin(t * 0.61)) * 0.05 * push
        // As long as someone is at the wheel and the tires hold: forward into them, and back again.
        let beat = b.held % 110
        if b.held > 0, !b.isStill, b.aboard > 0, b.out == 0, !b.wear.isFlat, b.held < 660 {
            b.wear.lurch = beat < 10 ? 0.045 * Float(beat) : beat < 34 ? 0.45 - 0.032 * Float(beat - 10) : beat < 50 ? -0.318 + 0.0199 * Float(beat - 34) : 0
        } else { b.wear.lurch *= 0.8; if abs(b.wear.lurch) < 0.01 { b.wear.lurch = 0 } }
        if b.kind == .car, b.aboard == 0, b.out > 0, !b.wear.isTipped, b.horde >= Self.tipping { b.tired += 1; if b.tired > 240 { b.wear.isTipped = true; tally.tipped += 1; drop(f, w, &b) } } else if !b.wear.isTipped { b.tired = 0 }
        if b.isStill, b.aboard > 0, b.horde == 0, b.quiet > Self.clear { emerge(f, w, &b) }
        ride(f, w, &b)
        // Gone: those still in it drive on. A car that was left waits for the tow truck, and is back as it was.
        if b.quiet > Self.clear, b.aboard > 0, !b.wear.isFlat || b.isStill { b.held = 0 }
        if b.quiet > Self.mended { if !b.wear.isWhole || b.out > 0 || b.blows > 0 || b.held > 0 { drop(f, w, &b); b.aboard = b.isStill ? 0 : 1 + Int32(luck & 1); b.out = 0; b.blows = 0; b.held = 0; b.wear = CarWear(); tally.mended += 1 }; b.quiet = 0 }
        b.fists = 0
    }

    /// Someone who runs from the horde gets into a parked car and pulls the door shut.
    private func shelter(_ f: Frame, _ w: CrowdWorld, _ k: Int) {
        let c = f.c, b = bodies[k]; guard b.isCar, (UInt64(k) &* 7 &+ f.step) % 28 < 4 else { return }
        f.grid.near(SIMD2(b.at.x, b.at.y), b.half.x + 0.6) { i in
            guard c.kind[i] == .civilian, c.posture[i] == .running, c.fear[i] > 120, c.infection[i] == 0, c.home[i] != Store.none, c.flags[i].isDisjoint(with: [.limp, .ordered, .airborne, .stray]), b.meets(c.height[i]), w.life.minds[i].act == .none else { return true }
            let o = simd_abs(b.local(c.place[i])) - b.half; guard o.x < 0.1, o.y < 0.5 else { return true }
            w.goIn(i); bodies[k].guest = Int32(i); bodies[k].guestSerial = c.generation[i]; bodies[k].aboard = 1; bodies[k].quiet = 0; tally.hid += 1; return false }
    }
    /// Whoever hid in it, if they still do.
    func guest(_ f: Frame, _ k: Int) -> Int? { let i = Int(bodies[k].guest)
        return i >= 0 && f.c.generation[i] == bodies[k].guestSerial && f.c.flags[i].contains(.alive) && f.c.posture[i] == .working ? i : nil }
    /// It is quiet out there again.
    private func emerge(_ f: Frame, _ w: CrowdWorld, _ b: inout Body) {
        defer { b.guest = -1; b.aboard = 0 }
        let i = Int(b.guest); guard i >= 0, f.c.generation[i] == b.guestSerial, f.c.flags[i].contains(.alive), f.c.posture[i] == .working else { return }
        for side: Float in [1, -1] { let q = b.world([0, (b.half.y + 0.3) * side]), n = f.ground.node(f.ground.cellOf(q), b.at.z)
            if n >= 0, f.ground.clearance(q, b.at.z).d >= Frame.room { w.stepOut(i, at: q, Float(f.ground.z[n])); return } }
    }

    /// One climbs onto the hood and one onto the roof, and there they beat on the glass.
    private func ride(_ f: Frame, _ w: CrowdWorld, _ b: inout Body) {
        let c = f.c, life = w.life
        for n in 0..<2 { var r = n == 0 ? b.riders.0 : b.riders.1; defer { if n == 0 { b.riders.0 = r } else { b.riders.1 = r } }
            if r.row >= 0 { let i = Int(r.row)
                guard c.generation[i] == r.generation, c.flags[i].contains(.alive), life.minds[i].act == .mount else { r = Rider(); continue }
                guard b.held > 0, b.aboard > 0, !b.wear.isTipped else { hop(f, w, b, i, n); r = Rider(); continue }
                r.clock += 1; let u = min(1, Float(r.clock) / 24), top = b.world(n == 0 ? [b.half.x * 0.68, 0] : [-b.half.x * 0.12, 0]), z = b.at.z + b.tall * (n == 0 ? Self.belt : 1)
                let p = SIMD2(r.from.x, r.from.y), q = p + (top - p) * max(0, u * 1.6 - 0.6)
                c.place[i] = q; c.height[i] = r.from.z + (z - r.from.z) * min(1, u * 1.5); c.velocity[i] = .zero; c.stride[i] &+= 1900
                c.posture[i] = u < 1 ? .climbing : .striking; f.turn(i, n == 0 ? -b.heading : b.heading, 0.3); if u >= 1 { b.blows += Int32(f.step & 1) }
                continue }
            guard b.held > 60 + Int32(n) * 90, b.aboard > 0, b.horde >= Self.holding + 2 + Int32(n), f.step % 30 == UInt64(n) else { continue }
            let from = b.world(n == 0 ? [b.half.x + 0.2, 0] : [-b.half.x - 0.2, 0])
            f.grid.near(from, 0.7) { j in
                guard c.kind[j] == .zombie || c.kind[j] == .runner, life.minds[j].generation == c.generation[j], life.minds[j].act == .none, life.minds[j].marks & (Mind.legs | Mind.arms) == 0,
                      c.flags[j].isDisjoint(with: [.airborne, .stray, .limp]), c.posture[j] != .dead, c.posture[j] != .down, c.posture[j] != .rising else { return true }
                r = Rider(row: Int32(j), generation: c.generation[j], clock: 0, from: [c.place[j].x, c.place[j].y, c.height[j]])
                life.minds[j].act = .mount; life.minds[j].clock = 0; c.flags[j].insert(.limp); c.velocity[j] = .zero; return false }
        }
    }
    private func hop(_ f: Frame, _ w: CrowdWorld, _ b: Body, _ i: Int, _ n: Int) {
        let c = f.c; w.life.dismiss(f, i); c.flags[i].remove(.limp); c.flags[i].insert(.airborne); c.posture[i] = .standing
        c.velocity[i] = b.turned(n == 0 ? [1.6, 0] : [0, 1.6]); c.lift[i] = 0.8
    }
    private func drop(_ f: Frame, _ w: CrowdWorld, _ b: inout Body) {
        for n in 0..<2 { let r = n == 0 ? b.riders.0 : b.riders.1, i = Int(r.row); if i >= 0, f.c.generation[i] == r.generation, f.c.flags[i].contains(.alive), w.life.minds[i].act == .mount { hop(f, w, b, i, n) } }
        b.riders = (Rider(), Rider()) }
    /// Whoever rode on a car that is gone.
    func strand(_ f: Frame, _ w: CrowdWorld) { guard w.life.tally.horde > 0 else { return }
        for b in 0..<w.life.busyCount { let i = Int(w.life.busy[b]); guard w.life.minds[i].act == .mount else { continue }
            var known = false; for k in 0..<count where Int(bodies[k].riders.0.row) == i || Int(bodies[k].riders.1.row) == i { known = true }
            if !known { w.life.dismiss(f, i); f.c.flags[i].remove(.limp); f.c.flags[i].insert(.airborne); f.c.posture[i] = .standing } } }
    /// All of it is over at once: before time is skipped, and when the theatre ends.
    func release(_ f: Frame, _ w: CrowdWorld) { for k in 0..<count where bodies[k].isCar && (bodies[k].held > 0 || bodies[k].blows > 0 || bodies[k].out > 0 || bodies[k].guest >= 0) {
        if bodies[k].guest >= 0 { emerge(f, w, &bodies[k]) }; drop(f, w, &bodies[k]); bodies[k].aboard = bodies[k].isStill ? 0 : 1 + Int32(Keyed.mix(bodies[k].id) & 1); (bodies[k].out, bodies[k].blows, bodies[k].held, bodies[k].fists, bodies[k].quiet) = (0, 0, 0, 0, 0); bodies[k].wear = CarWear(); isMoving = true } }

    // MARK: Its windows, for `Windows`

    /// The car someone at `p` would go for: one that stands, with people in it. Side 0 is its left.
    func prey(_ p: SIMD2<Float>, _ z: Float) -> (id: InstanceID, side: Int)? {
        guard count > 0 else { return nil }
        var best: (InstanceID, Int)?, near: Float = 3
        for y: Float in [-1, 0, 1] { for x: Float in [-1, 0, 1] { view.near(p + SIMD2(x, y) * 2.6) { k in let b = bodies[k]
            guard b.isCar, b.aboard > 0, b.held > 0, !b.wear.isTipped, b.meets(z) else { return }
            let l = b.local(p), d = simd_length(simd_max(simd_abs(l) - b.half, .zero)); if d < near { near = d; best = (b.id, l.y > 0 ? 0 : 1) } } } }
        return best
    }
    func pane(_ k: Int, _ side: Int) -> Pane { let b = bodies[k], s: Float = side == 0 ? 1 : -1, p = b.world([b.half.x * (b.kind == .truck ? 0.6 : 0.05), b.half.y * s]), n = b.turned([0, s])
        return Pane(instance: b.id, at: [p.x, p.y, b.at.z + min(0.55, b.tall * Self.belt)], out: n, wide: 0.5, tall: b.tall * 0.3) }
    func isTruck(_ k: Int) -> Bool { bodies[k].kind == .truck }
    func beat(_ k: Int, _ fists: Int32) { bodies[k].fists += fists; if bodies[k].held == 0 { bodies[k].held = 1 } }
    func show(_ k: Int, _ side: Int, _ look: PaneLook) { bodies[k].wear[side] = look }
    func take(_ k: Int) { bodies[k].aboard -= 1; bodies[k].out += 1 }
    func back(_ k: Int) { bodies[k].aboard += 1; bodies[k].out -= 1 }
    /// The door goes with the first who is pulled through it.
    func tear(_ k: Int, _ side: Int) { if bodies[k].wear.door == 0 { bodies[k].wear.door = UInt8(side + 1) } }
    /// On the far side from all this somebody gets out and runs.
    func flee(_ f: Frame, _ w: CrowdWorld, _ k: Int, _ side: Int, _ i: Int) -> Bool {
        let b = bodies[k], q = b.world([0, (b.half.y + 0.3) * (side == 0 ? -1 : 1)]), n = f.ground.node(f.ground.cellOf(q), b.at.z); guard n >= 0, f.ground.clearance(q, b.at.z).d >= Frame.room else { return false }
        take(k); w.stepOut(i, at: q, Float(f.ground.z[n])); f.c.fear[i] = 255; f.c.posture[i] = .running; f.turn(i, b.turned([0, side == 0 ? -1 : 1]), 1); tally.fled += 1; return true }

    /// A round met one. In the body it leaves a mark, through the glass it leaves a hole.
    func hit(_ k: Int, _ at: SIMD3<Float>, _ damage: Float, isGlass: Bool) { guard bodies[k].isCar else { return }
        bodies[k].blows += Int32(damage / 12); if isGlass { let side = bodies[k].local(SIMD2(at.x, at.y)).y > 0 ? 0 : 1; bodies[k].wear[side] = bodies[k].wear[side] == .whole ? .cracked : .broken } }

    /// A blast near by dents them and breaks the glass on that side. The tires hold: nobody at the wheel is stranded by it.
    func shake(_ p: SIMD3<Float>, _ reach: Float, _ most: Float) {
        for k in 0..<count where bodies[k].isCar && abs(bodies[k].at.z - p.z) < 1.5 { let b = bodies[k], l = b.local(SIMD2(p.x, p.y)), d = simd_length(simd_max(simd_abs(l) - b.half, .zero)); guard d < reach else { continue }
            let force = most * (1 - d / reach); guard force > 60 else { continue }
            bodies[k].blows = max(b.blows, min(Self.flat, b.blows + Int32(force / 2))); let side = l.y > 0 ? 0 : 1
            bodies[k].wear[side] = force > 250 || b.wear[side] != .whole ? .broken : .cracked } }

    // MARK: Told to the app, and to the hash

    func news(_ perils: Perils) -> RoadNews { var r = RoadNews()
        for k in 0..<count where bodies[k].isCar { let b = bodies[k]
            if b.held > 0 || b.wear.isTipped || b.wear.isFlat || perils.halts(SIMD2(b.at.x, b.at.y), b.heading) { let p = SIMD2(b.road.x, b.road.y) + b.heading * (b.half.x + 0.05); r.stops.append(p) } else if b.isBlocked { r.stops.append(b.stop) }
            if b.honks { r.honks.append(SIMD2(b.at.x, b.at.y)) }
            if b.wear != CarWear() { r.cars[b.id] = b.wear } }
        return r }

    func fold(_ hash: UInt64) -> UInt64 { var h = hash
        for k in 0..<count { let b = bodies[k]; guard b.held > 0 || b.blows > 0 || b.out > 0 else { continue }
            for v in [b.id, UInt64(UInt32(bitPattern: b.blows)) << 32 | UInt64(UInt32(bitPattern: b.held)), UInt64(UInt32(bitPattern: b.riders.0.row)) << 32 | UInt64(UInt32(bitPattern: b.riders.1.row)), UInt64(UInt32(bitPattern: b.aboard)) << 32 | UInt64(b.at.x.bitPattern)] { h = (h ^ v) &* 0x100000001b3 } }
        return h }
}

import simd
import VoxelEngine

/// What the crowd remembers of one body in the God Box, beside its row.
struct Errant {
    var generation: UInt32 = 0, tuning = Tuning(), errand: Errand?, camp: UInt16 = 0
    /// Who struck it last, and whom it has taken on by itself.
    var striker: BodyID?, foe: BodyID?
    /// Steps until the next blow; until the arm of this one arrives; without a will of its own; until a new way may be asked for.
    var cooldown: UInt8 = 0, swing: UInt8 = 0, shut: UInt8 = 0, patience: UInt8 = 0
    /// What the next serial phase has to settle: see `Folk.Due`.
    var due: UInt8 = 0
    var nextPosture = Posture.standing
    var isHidden = false, isSwimming = false
    /// Its way: how many turns, the next one, and where it leads. `held`: steps without getting on.
    var turns: UInt8 = 0, turn: UInt8 = 0, held: UInt8 = 0
    var goal = SIMD2<Float>.zero, want = SIMD2<Float>.zero, face = SIMD2<Float>.zero, home = SIMD2<Float>.zero
    /// Hurt too small to show yet; how hard it came down; the ground under it.
    var owed: Float = 0, fall: Float = 0, level: Float = 0, hover: Float = 0
    /// The highest it has been since a doll carries it.
    var top = -Float.infinity
}

/// Everybody in the God Box: bodies that do as they are told instead of living by the crowd's law. There is none of it until a companion asks for something.
///
///     decide (in parts, own row only) -> settle (in order: blows, ways, landings) -> stir (in parts, own row only) -> missiles
final class Folk {
    enum Due { static let blow: UInt8 = 1, shot: UInt8 = 2, way: UInt8 = 4, landed: UInt8 = 8, tread: UInt8 = 16, splash: UInt8 = 32, meal: UInt8 = 64, grip: UInt8 = 128 }
    struct Missile { var shot: Shot, row: Int32, generation: UInt32, at, velocity: SIMD3<Float>, harm: Float, by: BodyID?, camp: UInt16, left: UInt16 }
    static let missiles = 512, cost = 9000

    let capacity: Int
    /// By row: the generation that lives by this law; 0 is nobody's.
    let own: UnsafeMutablePointer<UInt32>
    private(set) var isOn = false
    private(set) var errants: UnsafeMutablePointer<Errant>!, trails: UnsafeMutablePointer<SIMD2<Float>>!, mine: UnsafeMutablePointer<Int32>!, big: UnsafeMutablePointer<Int32>!
    var count = 0, bigCount = 0, turf: Turf!, finder: Wayfinder!, flying: [Missile] = [], wars: Set<UInt32> = [], hosts: Set<UInt16> = []
    /// Spawned since the last look round, so that nobody overlooks them.
    private(set) var newcomers: [Int32] = []
    private var arrivals = Set<Int32>()
    func arrived(_ i: Int) { if arrivals.insert(Int32(i)).inserted { newcomers.append(Int32(i)) } }
    func isNew(_ i: Int) -> Bool { !newcomers.isEmpty && arrivals.contains(Int32(i)) }
    /// 0 no blood, 1 some, 2 all of it.
    var gore: UInt8 = 2
    private var cursor = 0

    init(capacity: Int) { self.capacity = capacity; own = Life.zeroed(capacity) }
    deinit { own.deallocate(); errants?.deallocate(); trails?.deallocate(); mine?.deallocate(); big?.deallocate() }
    var bytes: Int { capacity * (isOn ? 4 + MemoryLayout<Errant>.stride + Wayfinder.points * 8 + 4 : 4) + (turf?.bytes ?? 0) + (finder?.bytes ?? 0) }

    func begin(_ w: CrowdWorld) { guard !isOn else { return }; isOn = true
        errants = .allocate(capacity: capacity); errants.initialize(repeating: Errant(), count: capacity); trails = Life.zeroed(capacity * Wayfinder.points); mine = Life.zeroed(capacity); big = Life.zeroed(capacity)
        flying.reserveCapacity(Self.missiles); newcomers.reserveCapacity(256); w.events.reserveCapacity(4096)
        turf = Turf(low: w.footing.view.low, high: w.bounds, revision: w.solids.revision); turf.bake(w.solids, w.isWild ? nil : w.footing.view, w.workers); finder = Wayfinder(turf) }

    func end() { guard isOn else { return }; isOn = false; errants.deallocate(); trails.deallocate(); mine.deallocate(); big.deallocate(); (errants, trails, mine, big) = (nil, nil, nil, nil); turf = nil; finder = nil; count = 0; bigCount = 0
        flying = []; wars = []; hosts = []; newcomers = []; arrivals = []; own.update(repeating: 0, count: capacity) }

    @inline(__always) func isOwn(_ i: Int, _ c: Columns) -> Bool { own[i] == c.generation[i] }
    /// Its memory; a newcomer in the row starts with a clean one.
    @inline(__always) func fresh(_ i: Int, _ c: Columns) -> UnsafeMutablePointer<Errant> { let e = errants + i; if e.pointee.generation != c.generation[i] { e.pointee = Errant(); e.pointee.generation = c.generation[i]; e.pointee.home = c.place[i]; e.pointee.level = c.height[i] }; return e }
    @inline(__always) func isKnown(_ i: Int, _ c: Columns) -> Bool { errants[i].generation == c.generation[i] }

    static func pair(_ a: UInt16, _ b: UInt16) -> UInt32 { UInt32(min(a, b)) << 16 | UInt32(max(a, b)) }
    @inline(__always) func areFoes(_ a: UInt16, _ b: UInt16) -> Bool { a != b && a != 0 && b != 0 && wars.contains(Self.pair(a, b)) }

    func fold(_ hash: UInt64, _ c: Columns, rows: Int) -> UInt64 { guard isOn else { return hash }; var h = WorldSim.fold(hash, own, rows * 4)
        for i in 0..<rows where own[i] == c.generation[i] { let e = errants[i]
            h = (h ^ UInt64(e.goal.x.bitPattern) ^ UInt64(e.want.x.bitPattern) << 32 ^ UInt64(e.want.y.bitPattern)) &* 0x9FB2_1C65_1E98_DF25; h ^= h >> 32
            h = (h ^ UInt64(e.cooldown) ^ UInt64(e.swing) << 8 ^ UInt64(e.shut) << 16 ^ UInt64(e.turn) << 24 ^ UInt64(e.turns) << 32 ^ UInt64(e.camp) << 40 ^ UInt64(e.level.bitPattern)) &* 0x9FB2_1C65_1E98_DF25; h ^= h >> 32 }
        for m in flying { h = (h ^ UInt64(m.at.x.bitPattern) ^ UInt64(m.at.z.bitPattern) << 32 ^ UInt64(m.shot.rawValue) << 20) &* 0x9FB2_1C65_1E98_DF25; h ^= h >> 32 }
        return h }

    // MARK: A step

    /// Between the crowd's own fight and its moving.
    func step(_ w: CrowdWorld) {
        let solids = w.solids; if !w.isTakingInGround { turf.refresh(solids, w.isWild ? nil : w.footing.view, w.workers) }
        let f = w.frame, c = f.c, life = w.life; count = 0; bigCount = 0
        if !newcomers.isEmpty { newcomers.removeAll(keepingCapacity: true); arrivals.removeAll(keepingCapacity: true) }
        for i in 0..<f.rows where own[i] == c.generation[i] && c.flags[i].contains(.alive) { mine[count] = Int32(i); count += 1
            if !errants[i].isHidden { c.flags[i].insert(.ordered); c.flags[i].remove([.lingering, .holding, .stray, .fighting]) }
            errants[i].nextPosture = c.posture[i]
            if !errants[i].isHidden, c.posture[i] != .dead, shape(i, c).radius > 0.56 { big[bigCount] = Int32(i); bigCount += 1 } }
        guard count > 0 || !flying.isEmpty else { return }
        let v = turf.view, parts = (count + 127) / 128
        w.workers.run(parts) { [self] k in for n in k * 128..<min(count, k * 128 + 128) { decide(f, v, life, Int(mine[n])) } }
        // Everyone chose against the same flags and postures, even across worker boundaries.
        for k in 0..<count { let i = Int(mine[k]); c.posture[i] = errants[i].nextPosture }
        settle(w, f)
        w.workers.run(parts) { [self] k in for n in k * 128..<min(count, k * 128 + 128) { stir(f, v, life, Int(mine[n])) } }
        fly(w, f)
    }

    @inline(__always) func nature(_ i: Int, _ c: Columns) -> UnsafeMutablePointer<Nature> { Nature.all + Int(c.kind[i].rawValue) }
    @inline(__always) func shape(_ i: Int, _ c: Columns) -> BodyRoom {
        if c.kind[i] == .vampire && c.posture[i] == .running { return BodyRoom(.bat) }
        return BodyRoom(c.kind[i], size: isKnown(i, c) ? errants[i].tuning.size : 1)
    }
    @inline(__always) func radius(_ i: Int, _ c: Columns) -> Float { shape(i, c).width }
    @inline(__always) func mass(_ i: Int, _ c: Columns) -> Float { let s = isKnown(i, c) ? errants[i].tuning.size : 1; return nature(i, c).pointee.mass * s * s * s }
    @inline(__always) func tall(_ i: Int, _ c: Columns) -> Float { let s = isKnown(i, c) ? errants[i].tuning.size : 1; switch c.posture[i] { case .down, .dead, .crawling, .sleeping: return min(0.2, nature(i, c).pointee.tall) * s; case .running where c.kind[i] == .vampire: return 0.22; default: return nature(i, c).pointee.tall * s } }
    @inline(__always) func row(_ id: BodyID?, _ f: Frame) -> Int? { guard let id, case let i = Int(id.index), i < f.rows, f.c.generation[i] == id.generation, f.c.flags[i].contains(.alive) else { return nil }; return i }
    /// Can be struck or shot at.
    @inline(__always) func isThere(_ i: Int, _ c: Columns) -> Bool { c.posture[i] != .dead && c.posture[i] != .working && !c.kind[i].isThing }
    @inline(__always) func paceOf(_ i: Int, _ e: Errant, _ c: Columns, _ life: Life, run: Bool) -> Float { let n = nature(i, c).pointee, m = life.minds[i]; var s = n.speed(c.kind[i], e.tuning, run: run)
        if m.generation == c.generation[i], m.has(Mind.legs), n.element != .air { s *= m.marks & Mind.legs == Mind.legs ? 0.3 : 0.65 }
        return s }

    // MARK: Deciding

    /// What one body wants in this step. Reads everybody, writes only itself.
    private func decide(_ f: Frame, _ t: Turf.View, _ life: Life, _ i: Int) {
        let c = f.c, e = errants + i, n = nature(i, c).pointee; e.pointee.due &= Due.landed | Due.tread | Due.splash; e.pointee.want = .zero; e.pointee.face = .zero; c.push[i] = .zero
        guard !e.pointee.isHidden else { return }
        c.infection[i] = 0
        // Down from the clouds in a heap: what the fall costs is settled where it ends.
        if life.minds[i].act == .limp { e.pointee.top = max(e.pointee.top, c.height[i]); return }
        if e.pointee.top > -.infinity { let deep = e.pointee.top - c.height[i]; e.pointee.top = -.infinity; if deep > 0 { e.pointee.fall = (2 * Frame.gravity * deep).squareRoot(); e.pointee.due |= Due.landed }; e.pointee.home = c.place[i]; e.pointee.level = c.height[i]; e.pointee.turns = 0 }
        if c.posture[i] == .dead || !c.flags[i].isDisjoint(with: [.limp, .airborne]) { return }
        // The city's fight struck it: it reels, and no more.
        if life.minds[i].act != .none { if life.minds[i].act == .stagger { e.pointee.shut = max(e.pointee.shut, 6) }; life.minds[i].act = .none }
        let p = c.place[i], z = c.height[i], g = c.generation[i]
        if e.pointee.cooldown > 0 { e.pointee.cooldown -= 1 }; if e.pointee.patience > 0 { e.pointee.patience -= 1 }
        defer { room(f, i, p, z) }
        if c.posture[i] == .down || c.posture[i] == .rising { e.pointee.swing = 0; if c.timer[i] > 0 { c.timer[i] -= 1 } else if c.posture[i] == .down { e.pointee.nextPosture = .rising; c.timer[i] = 18 } else { e.pointee.nextPosture = .standing }; return }
        if e.pointee.shut > 0 { e.pointee.shut -= 1; e.pointee.swing = 0; if c.posture[i] != .grabbed { e.pointee.nextPosture = .staggered }; return }
        // Foes on sight, a few times a second.
        var errand = e.pointee.errand; let camp = e.pointee.camp
        if camp != 0, hosts.contains(camp) { let isFree: Bool = switch errand { case .steer?, .flee?, .sleep?, .feed?, .drink?, .attack?: false; default: true }
            if !isFree { e.pointee.foe = nil } else {
                if (f.step &+ UInt64(i)) % 9 == 0 { e.pointee.foe = seek(f, i, p, z, camp, e.pointee.foe) }
                if let j = row(e.pointee.foe, f), isThere(j, c), simd_distance(p, c.place[j]) < 11 { errand = .attack(e.pointee.foe!) } else { e.pointee.foe = nil } } } else { e.pointee.foe = nil }
        var posture = Posture.standing, way = SIMD2<Float>.zero, speed: Float = 0; e.pointee.hover = n.hover * max(0.7, e.pointee.tuning.size) + e.pointee.tuning.hover
        let walk = paceOf(i, e.pointee, c, life, run: false), run = paceOf(i, e.pointee, c, life, run: true)
        switch errand {
        case nil:
            // Left to itself: a few steps about the place, and mostly none.
            let beat = f.step &+ UInt64(g &* 7919) &+ UInt64(i &* 61), k = beat >> 7, r = f.keyed.bits(i, g, k, .linger)
            if r % 100 < 38 { let a = Keyed.unit(r >> 8) * 2 * .pi, q = e.pointee.home + SIMD2(cos(a), sin(a)) * (0.6 + 2.4 * Keyed.unit(r >> 30)), d = q - p
                if simd_length_squared(d) < 36 { if simd_length(d) > 0.3 { way = simd_normalize(d); speed = walk } } else { e.pointee.home = p } }
        case .stay?: break
        case .sleep?: posture = .sleeping; e.pointee.hover = 0
        case let .steer(v)?: let l = simd_length(v); if l > 1e-3 { way = v / l; speed = min(l, run) }
        case let .go(q, isRunning)?: let d = SIMD2(q.x, q.y) - p, l = simd_length(d), near = 0.3 + n.radius * e.pointee.tuning.size
            // The last steps to a place somebody else stands on are not fought for.
            if l > near, !(l < 1.3 && e.pointee.held > 12) { way = heading(f, t, i, p, SIMD2(q.x, q.y), n); speed = min(isRunning ? run : walk, l * 3) }
        case let .follow(o)?: if let j = row(o, f) { let q = c.place[j], l = simd_distance(p, q), gap = 0.6 + radius(i, c) + radius(j, c); if l > gap { way = heading(f, t, i, p, q, n); speed = l > gap + 2.5 ? run : max(walk, min(run, simd_length(c.velocity[j]))) } else { e.pointee.face = q - p } }
        case let .flee(q)?: way = flight(f, t, i, p, SIMD2(q.x, q.y), n); speed = run
        case let .attack(o)?: if let j = row(o, f), isThere(j, c) { (way, speed, posture) = fight(f, t, i, j, p, z, n, run) }
        case let .strike(q)?: let at = SIMD2(q.x, q.y), l = simd_distance(p, at), arm = (n.reach + n.radius) * e.pointee.tuning.size * max(0.4, e.pointee.tuning.reach) + 0.7
            // A wall keeps it at arm's length of the middle; it strikes where it is stopped.
            if l > arm, !(l < arm + 3 && e.pointee.held > 10) { way = heading(f, t, i, p, at, n); speed = run; e.pointee.swing = 0 } else { e.pointee.face = at - p; posture = swing(e, n) }
        case let .feed(o)?: if let j = row(o, f) { let q = c.place[j], l = simd_distance(p, q); if l > 0.35 + radius(i, c) + radius(j, c) * 0.6 { way = heading(f, t, i, p, q, n); speed = run } else { e.pointee.face = q - p; posture = .feeding; e.pointee.hover = 0; if (f.step &+ UInt64(i)) % 75 == 0 { e.pointee.due |= Due.meal } } }
        case let .drink(o)?: if let j = row(o, f), c.posture[j] != .working { let q = c.place[j], l = simd_distance(p, q); if l > 0.25 + radius(i, c) + radius(j, c) { way = heading(f, t, i, p, q, n); speed = run } else { e.pointee.face = q - p; posture = c.posture[j] == .dead || c.posture[j] == .down ? .feeding : .striking; e.pointee.due |= Due.grip } }
        }
        if posture != .striking, e.pointee.swing > 0 { e.pointee.swing = 0 }
        if speed > 0, way != .zero { e.pointee.want = way * speed; posture = posture == .standing || posture == .sleeping ? (speed > (walk + run) * 0.5 ? .running : .walking) : posture }
        if e.pointee.isSwimming, n.element == .land, posture == .walking || posture == .running || posture == .standing { posture = .wading; e.pointee.want *= 0.55 }
        let m = life.minds[i]; if m.generation == g, m.marks & Mind.legs == Mind.legs, n.element != .air, n.isUpright, posture == .walking || posture == .running || posture == .standing { posture = .crawling }
        e.pointee.nextPosture = posture
    }

    /// Room between bodies: everyone steps out of the others, the light more than the heavy.
    @inline(__always) private func room(_ f: Frame, _ i: Int, _ p: SIMD2<Float>, _ z: Float) {
        let c = f.c, mine = shape(i, c), weight = mass(i, c)
        var push = SIMD2<Float>.zero
        // A queue is not a shove. Step around someone in front, or wait until
        // they move. Deliberate sideways motion remains free.
        let want = errants[i].want
        var take = want
        @inline(__always) func extent(_ k: Int, _ b: BodyRoom, _ u: SIMD2<Float>) -> Float {
            let length = b.length == 0 ? 0 : b.length * abs(simd_dot(f.facing(k), u))
            let rest = c.posture[k] == .feeding || c.posture[k] == .sleeping || c.posture[k] == .down
            return (b.width + length) * (rest ? 0.72 : 1)
        }
        @inline(__always) func meet(_ j: Int, _ theirs: BodyRoom) {
            let d = p - c.place[j], far = mine.radius + theirs.radius + 0.24, l2 = simd_length_squared(d)
            guard l2 < far * far, abs(c.height[j] - z) < 0.5, c.flags[j].isDisjoint(with: .limp), isThere(j, c) else { return }
            let l = l2.squareRoot(), u = l > 1e-3 ? d / l : f.apart(i, j)
            let reach = extent(i, mine, u) + extent(j, theirs, u) + 0.015
            let heavy = mass(j, c), share = heavy / max(0.001, heavy + weight)
            let toward = -simd_dot(take, u), leading = max(0, -simd_dot(c.velocity[j], u))
            if toward > leading, l < reach + (toward - leading) * 0.15 {
                let wait = (toward - leading) * min(1, 2 * share)
                let side = SIMD2(-u.y, u.x)
                take += u * wait + side * ((simd_dot(want, side) < -0.05 ? -0.5 : 0.5) * wait)
            }
            let closing = max(0, simd_dot(c.velocity[j] - c.velocity[i], u)) * Frame.dt
            let into = reach - l + closing
            if into > 0.0005 { push += u * (into * share) }
        }
        f.grid.near(p, mine.radius + 0.8) { j in
            if j != i { let b = shape(j, c); if b.radius <= 0.56 { meet(j, b) } }
            return true
        }
        for k in 0..<bigCount where Int(big[k]) != i { let j = Int(big[k]); meet(j, shape(j, c)) }
        errants[i].want = take
        let l = simd_length(push); if l > 0.115 { push *= 0.115 / l }
        c.push[i] = SIMD2(Float16(push.x), Float16(push.y))
    }

    private func seek(_ f: Frame, _ i: Int, _ p: SIMD2<Float>, _ z: Float, _ camp: UInt16, _ had: BodyID?) -> BodyID? {
        let c = f.c; var best = -1, near: Float = 49, seen = 0; let old = row(had, f)
        f.grid.near(p, 7) { j in guard j != i, isKnown(j, c), areFoes(camp, errants[j].camp), isThere(j, c) else { return true }
            var d = simd_distance_squared(p, c.place[j]); if j == old { d *= 0.6 }; if d < near { near = d; best = j }; seen += 1; return seen < 60 }
        return best >= 0 ? f.id(best) : nil }

    @inline(__always) private func swing(_ e: UnsafeMutablePointer<Errant>, _ n: Nature) -> Posture {
        if e.pointee.swing > 0 { e.pointee.swing -= 1; if e.pointee.swing == 0 { e.pointee.due |= Due.blow }; return .striking }
        guard e.pointee.cooldown == 0 else { return e.pointee.cooldown > n.beat &- 8 ? .striking : .standing }
        e.pointee.swing = max(4, n.beat / 4); e.pointee.cooldown = n.beat; return .striking }

    private func fight(_ f: Frame, _ t: Turf.View, _ i: Int, _ j: Int, _ p: SIMD2<Float>, _ z: Float, _ n: Nature, _ run: Float) -> (SIMD2<Float>, Float, Posture) {
        let c = f.c, e = errants + i, q = c.place[j], d = q - p, l = simd_length(d), size = e.pointee.tuning.size, gap = l - radius(i, c) - radius(j, c), arm = n.reach * size * max(0.4, e.pointee.tuning.reach)
        let shot = e.pointee.tuning.shot ?? n.shot; e.pointee.face = d
        // Down to whoever cannot fly.
        if n.hover > 0 || e.pointee.tuning.hover > 0, l < 2.5 { e.pointee.hover = max(0.1, c.height[j] - e.pointee.level + 0.15) }
        let isLevel = c.height[j] < z + tall(i, c) + 0.7 && c.height[j] + tall(j, c) > z - 0.5
        if gap < arm, isLevel, sees(f, i, j) { return (.zero, 0, swing(e, n)) }
        if shot != nil, gap < n.range * max(1, min(2, e.pointee.tuning.reach)), sees(f, i, j) {
            if e.pointee.cooldown == 0 { e.pointee.cooldown = max(n.beat, 30); e.pointee.due |= Due.shot }
            return (.zero, 0, .aiming) }
        return (heading(f, t, i, p, q, n), run, .running) }

    private func sees(_ f: Frame, _ i: Int, _ j: Int) -> Bool { let c = f.c, a = SIMD3(c.place[i].x, c.place[i].y, c.height[i] + tall(i, c) * 0.75), b = SIMD3(c.place[j].x, c.place[j].y, c.height[j] + tall(j, c) * 0.7); return f.solids.trace(from: a, to: b) == nil }

    /// Away from there, along whatever is in the way.
    private func flight(_ f: Frame, _ t: Turf.View, _ i: Int, _ p: SIMD2<Float>, _ q: SIMD2<Float>, _ n: Nature) -> SIMD2<Float> {
        let d = p - q, l = simd_length(d), out = l > 1e-2 ? d / l : f.facing(i), climb = n.climb * errants[i].tuning.size; var best = out, most = -Float.infinity
        let body = shape(i, f.c)
        for k in 0..<8 { let a = Float(k) * .pi / 4, u = SIMD2(out.x * cos(a) - out.y * sin(a), out.x * sin(a) + out.y * cos(a)); guard t.isClear(p, p + u * 1.5, n.element, climb, body.width, n.isGiant ? body.height * 0.32 : 0) else { continue }
            let worth = simd_dot(u, out) + 0.35 * simd_dot(u, f.facing(i)); if worth > most { most = worth; best = u } }
        return best }

    /// Straight there while nothing is in the way, else along the way that was found.
    private func heading(_ f: Frame, _ t: Turf.View, _ i: Int, _ p: SIMD2<Float>, _ q: SIMD2<Float>, _ n: Nature) -> SIMD2<Float> {
        let e = errants + i, d = q - p, l = simd_length(d); guard l > 1e-3 else { return .zero }
        if n.element == .air || e.pointee.tuning.hover > 0.8 { return d / l }
        if e.pointee.turns > 0, simd_distance_squared(e.pointee.goal, q) > max(1.5, l * l * 0.06) { e.pointee.turns = 0 }
        if e.pointee.turns > 0 { var at = trails[i * Wayfinder.points + Int(e.pointee.turn)]
            while simd_distance_squared(p, at) < 0.018 { e.pointee.turn += 1; if e.pointee.turn >= e.pointee.turns { e.pointee.turns = 0; return d / l }; at = trails[i * Wayfinder.points + Int(e.pointee.turn)] }
            if e.pointee.held > 25, e.pointee.patience == 0 { e.pointee.turns = 0; e.pointee.goal = q; e.pointee.due |= Due.way }
            return simd_normalize(at - p) }
        let body = shape(i, f.c)
        if e.pointee.patience == 0, (f.step &+ UInt64(i)) % 5 == 0 || e.pointee.held > 8, !t.isClear(p, p + d * min(1, 2.5 / l), n.element, n.climb * e.pointee.tuning.size, body.width, n.isGiant ? body.height * 0.32 : 0) { e.pointee.goal = q; e.pointee.due |= Due.way }
        return d / l }

    // MARK: Settling

    /// Everything that changes a second body, in the order of rows.
    private func settle(_ w: CrowdWorld, _ f: Frame) {
        let c = f.c; var left = Self.cost
        for k in 0..<count { let i = Int(mine[k]), e = errants + i, due = e.pointee.due; guard due != 0 else { continue }; e.pointee.due &= Due.way
            guard c.flags[i].contains(.alive) else { continue }
            if due & Due.landed != 0 { let v = e.pointee.fall; e.pointee.fall = 0; if v > 3.2, nature(i, c).pointee.element != .air { w.wound(i, (v - 3.2) * 0.14, .zero, .crush, by: e.pointee.striker) }; if mass(i, c) >= 20 { w.note(.step(at: at(i, c), mass: mass(i, c))) } }
            if due & Due.tread != 0 { w.note(.step(at: at(i, c), mass: mass(i, c))); trample(w, f, i) }
            if due & Due.splash != 0 { w.note(.splash(at: at(i, c))) }
            guard c.posture[i] != .dead else { continue }
            if due & Due.blow != 0 { blow(w, f, i) }
            if due & Due.shot != 0, let j = target(i, f) { let n = nature(i, c).pointee, s = e.pointee.tuning.shot ?? n.shot ?? .stone, way = c.place[j] - c.place[i], l = max(0.01, simd_length(way)), u = way / l
                fire(w, s, from: at(i, c) + SIMD3(u.x, u.y, 0) * (radius(i, c) + 0.12) + SIMD3(0, 0, tall(i, c) * 0.7), to: aim(i, j, l, Flight.of(s), f), by: f.id(i), harm: 0.1 * e.pointee.tuning.strength) }
            if due & Due.meal != 0, case let .feed(o)? = e.pointee.errand, let j = row(o, f) { w.life.minds[i].bleed(3); if c.posture[j] == .dead { w.life.minds[j].eat() }; w.life.minds[j].bleed(2) }
            if due & Due.grip != 0, case let .drink(o)? = e.pointee.errand, let j = row(o, f), c.posture[j] != .dead { w.become(j); let v = fresh(j, c); v.pointee.shut = 3; v.pointee.striker = f.id(i); if c.posture[j] != .down { c.posture[j] = .grabbed } } }
        // Ways, for as many as the step has time for; the rest have their turn next.
        for k in 0..<count { let i = Int(mine[(k + cursor) % count]), e = errants + i; guard e.pointee.due & Due.way != 0 else { continue }; guard left > 0 else { cursor = (k + cursor) % count; return }
            let n = nature(i, c).pointee, body = shape(i, c)
            let r = finder.way(c.place[i], e.pointee.goal, n.element, n.climb * e.pointee.tuning.size, body.width, n.isGiant ? body.height * 0.32 : 0, into: trails + i * Wayfinder.points)
            left -= r.cost; e.pointee.due = 0; e.pointee.turns = UInt8(r.turns); e.pointee.turn = 0; e.pointee.held = 0; e.pointee.patience = r.arrives ? 20 : 120 } }

    @inline(__always) func at(_ i: Int, _ c: Columns) -> SIMD3<Float> { SIMD3(c.place[i].x, c.place[i].y, c.height[i]) }
    private func target(_ i: Int, _ f: Frame) -> Int? { if let j = row(errants[i].foe, f), isThere(j, f.c) { return j }; if case let .attack(o)? = errants[i].errand, let j = row(o, f), isThere(j, f.c) { return j }; return nil }
    /// Where it will be when the shot arrives.
    private func aim(_ i: Int, _ j: Int, _ far: Float, _ shot: Flight, _ f: Frame) -> SIMD3<Float> { let c = f.c, t = min(1.2, far / shot.speed), r = f.keyed.bits(i, c.generation[i], f.step, .turn), miss = (SIMD2(Keyed.unit(r), Keyed.unit(r << 24)) - 0.5) * 0.09 * far, q = c.place[j] + c.velocity[j] * t + miss; return SIMD3(q.x, q.y, c.height[j] + tall(j, c) * 0.6) }

    private func blow(_ w: CrowdWorld, _ f: Frame, _ i: Int) {
        let c = f.c, e = errants[i], n = nature(i, c).pointee, r = f.keyed.bits(i, c.generation[i], f.step, .bite), harm = 0.1 * e.tuning.strength * (0.75 + 0.5 * Keyed.unit(r)), reach = n.reach * e.tuning.size * max(0.4, e.tuning.reach)
        func hit(_ j: Int) { let d = c.place[j] - c.place[i], l = max(0.01, simd_length(d)), shove = min(3, 0.5 * (mass(i, c) / max(0.05, mass(j, c))).squareRoot()); w.wound(j, harm, SIMD3(d.x / l, d.y / l, n.isGiant ? 0.6 : 0) * shove, n.cause, by: f.id(i), dealt: true) }
        guard let j = target(i, f) else { if case let .strike(q)? = e.errand { w.note(.strike(at: q, force: min(4, 0.3 * e.tuning.strength))) }; return }
        // Whoever has stepped aside meanwhile is missed.
        guard simd_distance(c.place[i], c.place[j]) - radius(i, c) - radius(j, c) < reach * 1.35 + 0.1, sees(f, i, j) else { return }
        hit(j); guard mass(i, c) >= 20 else { return }
        w.note(.strike(at: at(j, c), force: 1)); let middle = c.place[j], camp = e.camp; var more: [Int] = []
        f.grid.near(middle, 0.8 * e.tuning.size) { k in if k != i, k != j, isThere(k, c), simd_distance(c.place[k], middle) < 0.8 * e.tuning.size, camp == 0 || !isKnown(k, c) || errants[k].camp != camp { more.append(k) }; return more.count < 12 }
        for k in more { hit(k) } }

    /// Under the feet of a giant only its own are safe.
    private func trample(_ w: CrowdWorld, _ f: Frame, _ i: Int) { let c = f.c, e = errants[i], n = nature(i, c).pointee; guard n.element == .land || n.element == .both, target(i, f) != nil else { return }
        let p = c.place[i], r = radius(i, c) * 0.7; var under: [Int] = []
        f.grid.near(p, r) { j in if j != i, isThere(j, c), simd_distance(c.place[j], p) < r, abs(c.height[j] - c.height[i]) < 0.6, mass(j, c) < mass(i, c) * 0.2, isKnown(j, c), areFoes(e.camp, errants[j].camp) { under.append(j) }; return under.count < 6 }
        for j in under { w.wound(j, 0.06 * e.tuning.strength, .zero, .crush, by: f.id(i), dealt: true) } }

    // MARK: Moving

    /// Takes one body along. Writes its own row only.
    private func stir(_ f: Frame, _ t: Turf.View, _ life: Life, _ i: Int) {
        let c = f.c, e = errants + i, dt = Frame.dt; guard !e.pointee.isHidden, c.flags[i].contains(.alive) else { return }
        let n = nature(i, c).pointee, z = c.height[i]
        if c.flags[i].contains(.airborne) { return soar(f, t, i, n) }
        if c.flags[i].contains(.limp) { guard c.posture[i] == .dead, life.minds[i].doll == Store.none else { return }
            // The dead come down with the ground they lie on, and float.
            let k = t.cellOf(c.place[i]), low = f.solids.support([c.place[i].x, c.place[i].y, z + 0.3]).z, level = max(low, t.wet[k] > Turf.deep ? t.z[k] + t.wet[k] - 0.12 : -.infinity)
            if level > -.infinity { c.height[i] = z + max(-0.16, min(0.05, level - z)) }; return }
        let p = c.place[i], climb = n.climb * max(0.5, e.pointee.tuning.size), a = t.cellOf(p); var element = n.element; if e.pointee.tuning.hover > 0.8 { element = .air }
        c.velocity[i] += (e.pointee.want - c.velocity[i]) * min(1, dt * (n.isGiant ? 3 : 7))
        let v = c.velocity[i], tuning = e.pointee.tuning
        let stepping = c.posture[i] == .walking || c.posture[i] == .running
        let hopping = tuning.hops && stepping
        // The first quarter is spent crouched. Recover the distance in flight,
        // never on the ground, and let a blocked hopper finish its leap.
        if hopping { c.stride[i] &+= c.posture[i] == .running ? 8192 : 4096 }
        let advance: Float = hopping ? (c.stride[i] < 16384 ? 0 : 4.0 / 3) : tuning.hops && c.posture[i] == .standing ? 0 : 1
        var q = p + v * (dt * advance) + SIMD2(Float(c.push[i].x), Float(c.push[i].y))
        let edge = t.low + 0.7, far = t.low + SIMD2(Float(t.width), Float(t.depth)) * Turf.cell - 0.7; q = simd_clamp(q, edge, far)
        if element != .air, q != p { let lead: Float = 0.15
            // Each way on its own, so that a wall is slid along.
            if q.x != p.x, !t.lets(a, t.cellOf([q.x + (q.x > p.x ? lead : -lead), p.y]), element, climb) { q.x = p.x; c.velocity[i].x *= 0.5 }
            if q.y != p.y, !t.lets(a, t.cellOf([q.x, q.y + (q.y > p.y ? lead : -lead)]), element, climb) { q.y = p.y; c.velocity[i].y *= 0.5 }
            if !t.lets(a, t.cellOf(q), element, climb) { q = p } }
        let body = shape(i, c), step: Float = n.isGiant ? body.height * 0.32 : 0
        let above: Float = element == .air ? z : -.infinity
        var flyOver = -Float.infinity
        if element == .air {
            let forward = simd_clamp(p + e.pointee.want * 0.5, edge, far)
            flyOver = t.walls.top(p, forward, body.width) + 0.08
        }
        if t.walls.blocked(p, q, body.width, step, above: above) {
            if t.walls.blocked(p, p, body.width, step, above: above) {
                q = t.escape(p, body.width, step, above: above, element)
            } else {
                if t.walls.blocked(p, [q.x, p.y], body.width, step, above: above) { q.x = p.x; c.velocity[i].x = 0 }
                if t.walls.blocked([q.x, p.y], q, body.width, step, above: above) { q.y = p.y; c.velocity[i].y = 0 }
                if t.walls.blocked(p, q, body.width, step, above: above) { q = p }
            }
        }
        if element == .air { flyOver = max(flyOver, t.walls.top(q, q, body.width) + 0.08) }
        let gone = simd_distance(p, q); c.place[i] = q
        let hoped = simd_length(e.pointee.want) * dt * advance; if hoped > 0.004, gone < hoped * 0.25 { e.pointee.held = min(250, e.pointee.held + 1) } else if e.pointee.held > 0 { e.pointee.held -= 1 }
        // The ground under the feet, exactly and at every other step.
        let k = t.cellOf(q); if gone > 1e-4 || (f.step &+ UInt64(i)) & 15 == 0 { if (f.step &+ UInt64(i)) & 1 == 0 || k != a { let s = n.isGiant || element == .air ? t.z[k] : f.solids.support([q.x, q.y, max(z, t.z[k] - 0.3) + climb + 0.05]).z; e.pointee.level = s > -.infinity ? s : t.z[k] } }
        var level = e.pointee.level; let wet = t.wet[k], isWet = wet > Turf.deep && element != .air && level < t.z[k] + wet - 0.1
        if isWet { level = max(level, t.z[k] + wet - (n.element == .land ? 0.4 : min(0.2, n.tall * 0.4))) } else if element == .air { level = max(level, t.z[k] + wet) }
        if isWet != e.pointee.isSwimming { e.pointee.isSwimming = isWet; if isWet, n.mass > 0.3 { e.pointee.due |= Due.splash } }
        let to = max(level + e.pointee.hover, flyOver), rise = to - z
        if rise < -1.4 * max(1, climb), element != .air { c.flags[i].insert(.airborne); c.lift[i] = 0; return }   // The ground is gone.
        c.height[i] = element == .air || e.pointee.hover > 0 ? z + max(-0.09, min(0.09, rise * 0.15)) : z + max(-0.16, min(0.13 * max(1, climb), rise * 0.5))
        // Facing, and the round of its legs or wings.
        let yaw = c.yaw[i], was = c.stride[i]
        if simd_length_squared(e.pointee.want) > 1e-5 { f.turn(i, e.pointee.want, n.isGiant ? 0.1 : 0.25) }
        else if simd_length_squared(e.pointee.face) > 1e-4 { f.turn(i, e.pointee.face, 0.3) }
        let turn = abs(Float(Int16(bitPattern: c.yaw[i] &- yaw))) / 65536
        let coasting = c.posture[i] == .standing && simd_length_squared(v) > 0.0004
        let pivot = turn > 0.002 && simd_length_squared(e.pointee.want) < 1e-5
        if c.posture[i] == .standing && (coasting || pivot) && tuning.travel.x > 0 { c.posture[i] = .walking }
        var on: Float = 0
        switch c.posture[i] {
        case .walking, .running, .wading, .crawling:
            if hopping { return }
            let running = c.posture[i] == .running && tuning.manner != .carrying
            let distance = (running ? tuning.travel.y : tuning.travel.x) * tuning.modelSize / 36
            if distance > 0 {
                let facing = f.facing(i)
                // Project the completed (wall-clipped) move onto the heading.
                // Neighbours can shove us, but they cannot wind up our legs.
                let forward = max(0, min(simd_dot(q - p, facing), simd_dot(v, facing) * dt))
                on = max(forward / distance, pivot ? turn * 2 : 0)
            } else if n.element == .air { on = 0.1 }
            else { on = gone / max(0.15, n.tall * tuning.size) }
        case .standing:
            if n.element == .air { on = 0.1 }
            else if tuning.hops { c.stride[i] = 0 }
            else if tuning.manner == .working || tuning.manner == .feeding { on = 0.024 }
        case .sleeping: on = 0.008
        case .staggered, .down, .rising: break
        default: on = 0.024
        }
        c.stride[i] &+= UInt16(truncatingIfNeeded: Int((on * 65536).rounded()))
        if n.isGiant, n.element != .air, gone > dt * 0.2, was >> 15 != c.stride[i] >> 15 { e.pointee.due |= Due.tread } }

    /// Through the air, thrown or jumping, against walls and down on whatever is there.
    private func soar(_ f: Frame, _ t: Turf.View, _ i: Int, _ n: Nature) {
        let c = f.c, e = errants + i, dt = Frame.dt; c.lift[i] -= Frame.gravity * dt; let p = c.place[i], z = c.height[i], edge = t.low + 0.7, far = t.low + SIMD2(Float(t.width), Float(t.depth)) * Turf.cell - 0.7
        var q = simd_clamp(p + c.velocity[i] * dt, edge, far); let a = SIMD3(p.x, p.y, z + 0.3), step = SIMD3(q.x, q.y, z + 0.3 + c.lift[i] * dt) - a, l = simd_length(step)
        if l > 1e-4, let hit = f.solids.trace(from: a, to: a + step * ((l + 0.16) / l)), hit.normal.z < 0.5 { let u = SIMD3(c.velocity[i].x, c.velocity[i].y, 0), into = simd_dot(u, hit.normal); if into < 0 { let b = (u - hit.normal * into * 1.3) * 0.7; c.velocity[i] = [b.x, b.y] }; q = p }
        let r = radius(i, c), low = min(z, z + c.lift[i] * dt)
        if t.walls.blocked(p, q, r, above: low) {
            q = t.escape(p, r, 0, above: low, n.element)
            c.velocity[i] *= -0.18
        }
        c.place[i] = q; var under = f.solids.support([q.x, q.y, max(z, z + c.lift[i] * dt) + 0.35]).z; let k = t.cellOf(q); if under == -.infinity { under = t.z[k] }
        let sea = t.wet[k] > Turf.deep ? t.z[k] + t.wet[k] - 0.35 : -.infinity, next = z + c.lift[i] * dt, isSea = sea > under; under = max(under, sea)
        guard next <= under else { c.height[i] = next; return }
        let hard = -c.lift[i]; c.height[i] = under; c.lift[i] = 0; c.velocity[i] *= 0.2; c.flags[i].remove(.airborne); e.pointee.level = isSea ? t.z[k] : under; e.pointee.home = q; e.pointee.turns = 0
        if isSea { e.pointee.due |= Due.splash; e.pointee.isSwimming = true; if c.posture[i] == .down { c.timer[i] = 10 } } else { e.pointee.fall = hard; e.pointee.due |= Due.landed; if c.posture[i] == .down || c.posture[i] == .staggered { c.posture[i] = .down; c.timer[i] = UInt16(20 + f.keyed.bits(i, c.generation[i], f.step, .linger) % 40) } else { c.posture[i] = .standing } } }

    /// How it looks beside what it does: its own colours, size and light, what its hands are at, and no blood where none is wanted.
    @inline(__always) func present(_ body: inout CrowdBody, _ i: Int, _ c: Columns) {
        if gore == 0 { body.flags = 0 }
        guard isKnown(i, c) else { return }; let t = errants[i].tuning
        if t.tinted > 0 { body.tint = UInt32(min(1, t.tinted) * 255) << 24 | t.tint & 0xFFFFFF }; body.coat = t.coat; body.metal = t.metal
        if c.kind[i] == .vampire && c.posture[i] == .running { body.z &+= 20 }
        else { body.size = FigureSize.code(t.modelSize) }
        if t.glow > 0 { body.glow = UInt8(min(1, t.glow) * 255) }
        guard let m = t.manner else { return }
        switch (c.posture[i], m) { case (.standing, .carrying), (.walking, .carrying), (.running, .carrying), (.standing, .working), (.standing, .seated), (.standing, .sleeping), (.standing, .feeding): body.posture = m.rawValue; default: break } }

    // MARK: What flies

    func fire(_ w: CrowdWorld, _ s: Shot, from a: SIMD3<Float>, to b: SIMD3<Float>, by id: BodyID?, harm: Float) {
        guard flying.count < Self.missiles else { return }; let k = Flight.of(s), d = b - a, l = simd_length(d); guard l > 1e-3 else { return }
        // Aimed high by as much as it will fall.
        let time = l / k.speed; var v = d / time; v.z += 0.5 * k.gravity * time
        var row: Int32 = -1, g: UInt32 = 0
        if let r = w.store.spawn(.round, at: [a.x, a.y], height: a.z) { let c = w.store.columns, i = Int(r.index); row = Int32(i); g = r.generation; c.look[i] = UInt16(s.rawValue) << 8; c.flags[i].insert([.limp, .ordered]); c.yaw[i] = Life.heading([v.x, v.y]); w.life.minds[i] = Mind(); w.life.minds[i].generation = g }
        let camp = self.row(id, w.frame).map { isKnown($0, w.store.columns) ? errants[$0].camp : 0 } ?? 0
        flying.append(Missile(shot: s, row: row, generation: g, at: a, velocity: v, harm: harm, by: id, camp: camp, left: UInt16(min(240, max(20, time * 30 * 2.5 + 15))))) }

    private func fly(_ w: CrowdWorld, _ f: Frame) {
        guard !flying.isEmpty else { return }; let c = f.c, dt = Frame.dt; var k = 0
        while k < flying.count { var m = flying[k]; let kind = Flight.of(m.shot), shooter = row(m.by, f) ?? -1
            m.velocity.z -= kind.gravity * dt; m.left -= 1; let from = m.at, to = from + m.velocity * dt, way = m.velocity / max(1e-6, simd_length(m.velocity)); var end: Float = 1, met = -1
            let wall = f.solids.trace(from: from, to: to); if let wall { end = simd_distance(from, wall.point) / max(1e-4, simd_distance(from, to)) }
            let mid = (from + to) / 2, reach = simd_distance(from, to) / 2 + 0.45
            func test(_ j: Int) { guard j != shooter, isThere(j, c), !(m.camp != 0 && isKnown(j, c) && errants[j].camp == m.camp) else { return }
                let r = max(0.16, radius(j, c)), high = tall(j, c), a = SIMD2(from.x, from.y) - c.place[j], d = SIMD2(to.x - from.x, to.y - from.y), dd = max(1e-6, simd_length_squared(d)), s = max(0, min(1, -simd_dot(a, d) / dd))
                guard s < end, simd_length_squared(a + d * s) < r * r, case let h = from.z + (to.z - from.z) * s, h > c.height[j] - 0.1, h < c.height[j] + high + 0.12 else { return }
                end = s; met = j }
            f.grid.near([mid.x, mid.y], reach) { j in if radius(j, c) <= 0.4 { test(j) }; return true }
            for b in 0..<bigCount { test(Int(big[b])) }
            m.at = from + (to - from) * end; let done = met >= 0 || wall != nil || m.left == 0 || m.at.z < -40
            if m.row >= 0, c.generation[Int(m.row)] == m.generation, c.flags[Int(m.row)].contains(.alive) { let i = Int(m.row); c.place[i] = [m.at.x, m.at.y]; c.height[i] = m.at.z; c.velocity[i] = [m.velocity.x, m.velocity.y]; c.stride[i] &+= 2600; c.yaw[i] = Life.heading([m.velocity.x, m.velocity.y])
                if done { w.store.remove(BodyID(index: UInt32(i), generation: m.generation)) } }
            guard done else { flying[k] = m; k += 1; continue }
            flying.swapAt(k, flying.count - 1); flying.removeLast()
            if m.left > 0 || met >= 0 || wall != nil { let stuff: Stuff = switch wall?.material { case .wood?: .wood; case .metal?: .metal; case .glass?: .glass; default: met >= 0 || wall?.instance == nil ? .soil : .stone }
                w.note(.impact(at: m.at, normal: wall?.normal ?? -way, along: way, stuff: stuff)) }
            func hit(_ j: Int, _ share: Float) { w.wound(j, m.harm * share, way * 0.5, kind.cause, by: m.by, at: m.at, dealt: true); guard c.posture[j] != .dead else { return }
                if kind.holds > 0, mass(j, c) < 20 { w.become(j); let e = fresh(j, c); e.pointee.shut = max(e.pointee.shut, kind.holds) }
                if kind.lift > 0, mass(j, c) < 5 { w.launch(f.id(j), [0, 0, kind.lift]) } }
            if met >= 0 { hit(met, 1) }
            if kind.blast > 0 { var near: [Int] = []; f.grid.near([m.at.x, m.at.y], kind.blast) { j in if j != met, j != shooter, isThere(j, c), simd_distance(c.place[j], [m.at.x, m.at.y]) < kind.blast, abs(c.height[j] - m.at.z) < 1, !(m.camp != 0 && isKnown(j, c) && errants[j].camp == m.camp) { near.append(j) }; return near.count < 16 }; for j in near { hit(j, 0.5) } } } }
}

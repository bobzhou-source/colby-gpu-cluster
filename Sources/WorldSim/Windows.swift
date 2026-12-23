import simd
import VoxelEngine

// Glass during a fight. The infected go for the windows of buildings with people in them: they pound, the glass cracks and bursts, and
// then somebody is dragged out over the sill, or one of them climbs in, or those inside have nailed boards across in time. Whose hands are
// more and faster decides which, and nobody appears or disappears: whoever is dragged out is one of those who were at work in there.

/// What is to be seen of a window beyond the building's own model.
public enum PaneLook: UInt8, Sendable, CaseIterable { case whole, cracked, broken, boarded }

/// A window somebody could reach.
struct Site: Sendable { var pane: Pane, machine: Int32
    var out: SIMD2<Float> { pane.out }
    /// A point at the window: `d` out from the glass, `u` along it, `z` up from its lower edge.
    @inline(__always) func point(_ d: Float, _ u: Float = 0, _ z: Float = 0) -> SIMD3<Float> {
        SIMD3(pane.at.x + out.x * d - out.y * u, pane.at.y + out.y * d + out.x * u, pane.at.z + z) }
}

/// All of them by where they are. Made whole on another thread and swapped whole; never changed.
struct WindowBook: Sendable {
    static let cell: Float = 4
    private(set) var sites: [Site] = []
    private var starts: [Int32] = [0], low = SIMD2<Float>.zero, across = 0, deep = 0

    init() {}
    /// Glass that belongs to no machine has nobody behind it who is counted, so it is left out.
    init(_ panes: [Pane], _ machines: [Truth.Machine]) {
        let found = panes.compactMap { p -> Site? in
            let q = p.at - SIMD3(p.out.x, p.out.y, 0) * 0.3
            guard let k = machines.firstIndex(where: { q.x >= $0.low.x && q.y >= $0.low.y && q.x <= $0.high.x && q.y <= $0.high.y }) else { return nil }
            return Site(pane: p, machine: Int32(k)) }
        guard let first = found.first else { return }
        var a = SIMD2(first.pane.at.x, first.pane.at.y), b = a; for s in found { let p = SIMD2(s.pane.at.x, s.pane.at.y); a = simd_min(a, p); b = simd_max(b, p) }
        low = a; let n = simd_int((b - a) / Self.cell) &+ 1; (across, deep) = (Int(n.x), Int(n.y))
        func at(_ s: Site) -> Int { let q = simd_int((SIMD2(s.pane.at.x, s.pane.at.y) - a) / Self.cell); return Int(q.y) * Int(n.x) + Int(q.x) }
        starts = Array(repeating: 0, count: across * deep + 1); for s in found { starts[at(s) + 1] += 1 }
        for k in 1..<starts.count { starts[k] += starts[k - 1] }
        sites = found.sorted { (at($0), $0.pane.at.x, $0.pane.at.y, $0.pane.at.z) < (at($1), $1.pane.at.x, $1.pane.at.y, $1.pane.at.z) }
    }

    /// The nearest window `p` stands in front of, with its sill between knee and chin of somebody at height `z`; or, `high`, one further up,
    /// where `luck` says which storey.
    func nearest(_ p: SIMD2<Float>, _ z: Float, high: Bool = false, luck: Int = 0) -> Int? {
        let lowest = z + (high ? Windows.upstairs : 0.02), highest = z + (high ? Windows.reach : 0.9)
        let q = (p - low) / Self.cell; guard !sites.isEmpty, q.x > -1, q.y > -1, q.x < Float(across) + 1, q.y < Float(deep) + 1 else { return nil }
        let x = Int(q.x.rounded(.down)), y = Int(q.y.rounded(.down)); var best: Int?, near: Float = high ? 9 : 3.6
        for v in max(0, y - 1)..<max(max(0, y - 1), min(deep, y + 2)) { for u in max(0, x - 1)..<max(max(0, x - 1), min(across, x + 2)) {
            for k in Int(starts[v * across + u])..<Int(starts[v * across + u + 1]) {
                let s = sites[k], to = p - SIMD2(s.pane.at.x, s.pane.at.y), ahead = simd_dot(to, s.out), far = simd_length(to), d = far + (high ? Float((k &* 5 ^ luck) & 3) * 1.4 : 0)
                if ahead > 0.2, abs(s.out.x * to.y - s.out.y * to.x) < 2, far < 3.6, d < near, s.pane.at.z > lowest, s.pane.at.z < highest { near = d; best = k } } } }
        return best
    }

    /// Every window beside somebody who hangs on the wall at height `z`: a bay either side of him, a storey above or below.
    /// Stops at the first one `visit` takes; allocates nothing.
    @discardableResult func forBeside(_ p: SIMD2<Float>, _ z: Float, _ visit: (Int) -> Bool) -> Bool {
        let q = (p - low) / Self.cell; guard !sites.isEmpty, q.x > -1, q.y > -1, q.x < Float(across) + 1, q.y < Float(deep) + 1 else { return false }
        let x = Int(q.x.rounded(.down)), y = Int(q.y.rounded(.down)); var found = false
        for v in max(0, y - 1)..<max(max(0, y - 1), min(deep, y + 2)) { for u in max(0, x - 1)..<max(max(0, x - 1), min(across, x + 2)) {
            for k in Int(starts[v * across + u])..<Int(starts[v * across + u + 1]) {
                let s = sites[k], to = p - SIMD2(s.pane.at.x, s.pane.at.y), up = s.pane.at.z - z, d = simd_length(SIMD3(to.x, to.y, up))
                guard simd_dot(to, s.out) > 0.05, abs(s.out.x * to.y - s.out.y * to.x) < 2.4, up > -0.5, up < 1.7, d < 3.2 else { continue }
                found = true
                if visit(k) { return true } } } }
        return found
    }
}

/// The windows something is happening at, forty at most.
final class Windows {
    static let most = 40, perHouse = 4
    /// How many one window draws, how many of them have room to strike, and from how far off the others come.
    static let crew: Int32 = 5, abreast: Int32 = 3, near: Float = 4.5
    /// Blows until the glass cracks and until it bursts; work until boards are up; steps nobody comes near before it is given up, and
    /// before a broken window is made whole. Two minutes of quiet.
    static let crack: Int32 = 45, burst: Int32 = 130, nailed: Int32 = 160, idle: UInt64 = 240, rest: UInt64 = 3600
    /// The pull over the sill: where it starts, where the body tips over, where it lies outside; at zero it is back in the room.
    static let gripped: Int32 = 30, over: Int32 = 110, landed: Int32 = 134
    /// How deep the opening goes into the wall.
    static let recess: Float = 0.5
    /// Sills above the ground that have to be climbed to, and the highest of them; how far from the wall and how far below the sill one hangs.
    static let upstairs: Float = 1.2, reach: Float = 14, hold: Float = 0.3
    /// How far below the sill those at a high window keep their feet, and how much lower the third one hangs.
    static let under: Float = 0.58, lower: Float = 0.6

    /// `falling`: whoever was pulled out further up has not hit the ground yet.
    /// `left`: nobody is busy there now, and the damage waits to be mended or used again.
    enum Stage: UInt8 { case free, pounded, opening, hauling, falling, entering, inside, leaving, left }
    struct Row { var index: Int32 = -1, generation: UInt32 = 0 }
    struct Slot { var site: Site, foot = SIMD3<Float>.zero, stage = Stage.free, look = PaneLook.whole, told = PaneLook.whole
        var serial: UInt32 = 0, clock: Int32 = 0, work: Int32 = 0, boards: Int32 = 0, hands: Int32 = 0, fists: Int32 = 0, crew: Int32 = 0
        /// Whoever leads the attack, and whoever is being pulled out. `pushed`: from inside.
        var lead = Row(), victim = Row(), pushed = false, high = false, last: UInt64 = 0
        /// The window of a car goes where the car goes: which car, on which side, and where it is among the movers in this step.
        var car: InstanceID = 0, flank = 0, mover = -1
        /// Further up: on which side of the window the first one hangs, places on the wall with room for a body, those taken in the step before
        /// and in this one, and how many are on the wall.
        var side: Float = 1, seats: UInt8 = 0, had: UInt8 = 0, taken: UInt8 = 0, wall: Int32 = 0
        var room: Int32 { high ? Int32(seats.nonzeroBitCount) : Windows.crew }
        var isBusy: Bool { stage != .free && stage != .left }
        /// Those outside have something to do.
        var isManned: Bool { stage == .pounded || stage == .opening || stage == .hauling }
        /// What whoever leads is at: with both feet on the ground, or up on the wall.
        var leading: Act { high ? .climb : .window }
        var out: SIMD2<Float> { site.pane.out } }
    private(set) var slots: UnsafeMutablePointer<Slot>
    private(set) var used = 0
    private(set) var book = WindowBook()
    /// The state of the buildings the book was made of, and how many machines there were.
    var made: UInt64?, machines = 0
    /// `turned`: on the way to a roof, and went for a window instead.
    struct Tally: Equatable { var cracked = 0, burst = 0, hauled = 0, saved = 0, entered = 0, boarded = 0, climbed = 0, fallen = 0, turned = 0 }
    private(set) var tally = Tally()
    /// Somebody is about who would break one.
    private(set) var isWanted = false
    /// The last window was given up, and whoever draws it has not heard yet.
    private var isUntold = false

    init() { slots = .allocate(capacity: Self.most); slots.initialize(repeating: Slot(site: Site(pane: Pane(instance: 0, at: .zero, out: .zero, wide: 0, tall: 0), machine: -1)), count: Self.most) }
    deinit { slots.deallocate() }
    var bytes: Int { Self.most * MemoryLayout<Slot>.stride + book.sites.count * MemoryLayout<Site>.stride }
    var broken: Int { (0..<Self.most).reduce(0) { $0 + (slots[$1].look == .broken ? 1 : 0) } }

    /// Slots keep their own copy of the window, so a new book never pulls one away under somebody.
    func open(_ b: WindowBook) { book = b }

    func fold(_ hash: UInt64) -> UInt64 {
        guard used > 0 else { return hash }
        var h = hash
        for k in 0..<Self.most where slots[k].stage != .free { let s = slots[k]
            for v in [UInt64(k) << 32 | UInt64(s.stage.rawValue) << 8 | UInt64(s.look.rawValue), UInt64(bitPattern: Int64(s.work)) << 32 ^ UInt64(bitPattern: Int64(s.boards)), UInt64(UInt32(bitPattern: s.lead.index)) << 32 | UInt64(UInt32(bitPattern: s.victim.index)), UInt64(bitPattern: Int64(s.clock)) ^ s.last << 20, s.site.pane.instance] { h = (h ^ v) &* 0x9E37_79B9_7F4A_7C15; h ^= h >> 29 } }
        return h
    }

    // MARK: The step

    /// After the melee, on the calling thread, in the order of rows and windows.
    func step(_ f: Frame, _ w: CrowdWorld) {
        isWanted = w.life.tally.horde > 0
        guard isWanted || used > 0 || isUntold else { return }
        if used > 0 {
            follow(f, w)
            gather(f, w)
            for k in 0..<Self.most where slots[k].isBusy { let s = slots[k]; run(f, w, k); if s.high, !slots[k].isBusy { loosen(f, w.life, s, k) } }
            tend(f, w, Int(f.step % UInt64(Self.most)))
        }
        if isWanted, !book.sites.isEmpty || w.movers.count > 0 { claim(f, w) }
        if used > 0 || isUntold { isUntold = false; for k in 0..<Self.most where slots[k].told != slots[k].look && slots[k].car == 0 { slots[k].told = slots[k].look; w.note(.pane(k, slots[k].site.pane, slots[k].look)) } }
    }

    private func holds(_ f: Frame, _ life: Life, _ r: Row, _ k: Int, _ act: Act) -> Int? {
        let i = Int(r.index); guard i >= 0, f.c.generation[i] == r.generation, f.c.flags[i].contains(.alive), life.minds[i].act == act, Int(life.minds[i].target) == k, life.minds[i].targetGeneration == slots[k].serial else { return nil }
        return i
    }
    private func send(_ life: Life, _ i: Int, _ k: Int, _ act: Act) { life.minds[i].act = act; life.minds[i].clock = 0; life.minds[i].target = Int32(k); life.minds[i].targetGeneration = slots[k].serial }

    /// Openings that moved since the last step. One whose car is gone or drives off lets go of everybody.
    private func follow(_ f: Frame, _ w: CrowdWorld) {
        for k in 0..<Self.most where slots[k].stage != .free && slots[k].car != 0 {
            guard let m = w.movers.index(slots[k].car), simd_length(w.movers.bodies[m].velocity) < 2.5 else { drop(f, w, k); continue }
            slots[k].mover = m; slots[k].site.pane = w.movers.pane(m, slots[k].flank)
            let q = slots[k].site.point(0.32).xy, n = f.ground.node(f.ground.cellOf(q), slots[k].foot.z); slots[k].foot = SIMD3(q.x, q.y, n >= 0 ? Float(f.ground.z[n]) : slots[k].foot.z)
        }
    }

    // MARK: On the wall
    //
    // Up to three at one window further up, moved by `Life.haul`: they hang below the sill with their arms over it, two side by side
    // and the third below them. In a climber's clock: which place is his, whether he has got `there`, and whether he had got to one before.

    private static let there: UInt8 = 0x80, before: UInt8 = 0x40
    /// How far either side of the middle of the window two of them hang below its sill.
    private static func spread(_ s: Site) -> Float { min(0.17, max(0.11, s.pane.wide / 2 - 0.11)) }
    static func place(_ s: Site, _ side: Float, _ seat: Int) -> SIMD3<Float> {
        let u = spread(s)
        return switch seat { case 0: s.point(hold, side * u, -under); case 1: s.point(hold, -side * u, -under - 0.03); default: s.point(hold, side * u * 0.25, -under - lower) } }
    private func slot(_ m: Mind) -> Int? { let k = Int(m.target); return k >= 0 && k < Self.most && slots[k].serial == m.targetGeneration && slots[k].isBusy && slots[k].high ? k : nil }

    /// Where somebody on the wall belongs, or nil when there is nothing more for him at that window.
    func spot(_ m: Mind) -> SIMD3<Float>? { guard let k = slot(m), slots[k].stage != .falling || slots[k].pushed else { return nil }; return Self.place(slots[k].site, slots[k].side, Int(m.clock & 3)) }
    /// How far somebody on the wall still is from his place: along the wall, out from it (positive nearer), and below it.
    func miss(_ m: Mind, _ p: SIMD2<Float>, _ z: Float) -> (u: Float, out: Float, up: Float)? {
        guard let k = slot(m) else { return nil }
        let s = slots[k], q = Self.place(s.site, s.side, Int(m.clock & 3)), along = SIMD2(-s.out.y, s.out.x), d = q.xy - p
        return (simd_dot(d, along), simd_dot(d, s.out), q.z - z) }
    func arrived(_ m: Mind) -> Bool { m.clock & Self.there != 0 }
    func arrive(_ m: inout Mind) { if m.clock & Self.before == 0 { tally.climbed += 1 }; m.clock |= Self.there | Self.before }

    /// The first free place at a window, or nil.
    private func seat(_ s: Slot) -> UInt8? { let free = s.seats & ~(s.taken | s.had); return free == 0 ? nil : UInt8(free.trailingZeroBitCount) }

    /// Off the ground, or off the way to the roof.
    private func hang(_ f: Frame, _ life: Life, _ i: Int, _ k: Int, _ seat: UInt8, foot: Float) {
        let c = f.c; send(life, i, k, .climb); life.minds[i].clock = seat; life.minds[i].post = [Self.place(slots[k].site, slots[k].side, Int(seat)).z, foot]
        life.order(f, i, .zero); c.goal[i] = Store.none; c.seat[i] = Seat.none; c.flags[i].insert(.limp); c.posture[i] = .climbing; c.velocity[i] = .zero; f.turn(i, -slots[k].out, 1)
        slots[k].taken |= 1 << seat
    }

    /// The places at a window where a body has room, wall behind it and no ledge in its way. Without the first one there is none.
    func seats(_ f: Frame, _ s: Site, _ side: Float, from p: SIMD2<Float>) -> UInt8 {
        var out: UInt8 = 0
        for k in 0..<3 {
            let q = Self.place(s, side, k), along = SIMD2(-s.out.y, s.out.x)
            let clear = [SIMD2<Float>(-0.12, -0.1), SIMD2(-0.12, 0.1), SIMD2(0.08, 0)].allSatisfy { a in let o = q.xy + s.out * a.x + along * a.y; return f.solids.trace(from: SIMD3(o.x, o.y, q.z - 0.1), to: SIMD3(o.x, o.y, q.z + 0.72)) == nil }
            guard clear, f.solids.trace(from: SIMD3(p.x, p.y, q.z + 0.3), to: SIMD3(q.x, q.y, q.z + 0.3)) == nil,
                  f.solids.trace(from: SIMD3(q.x, q.y, q.z + 0.1), to: SIMD3(q.x - s.out.x * 0.7, q.y - s.out.y * 0.7, q.z + 0.1)) != nil else { if k == 0 { return 0 }; continue }
            out |= 1 << k
        }
        return out
    }

    /// On the way to a roof: now and then somebody looks in at a window beside him, and stays there if there are people behind it.
    func pass(_ f: Frame, _ w: CrowdWorld, _ i: Int) -> Bool {
        let c = f.c, life = w.life, p = c.place[i], z = c.height[i]
        guard life.draw(f, i, 34) % 3 == 0 else { return false }
        var done = false
        book.forBeside(p, z) { n in
            let site = book.sites[n], m = Int(site.machine)
            guard m < w.staff.count else { return false }
            guard w.staff[m].inside > 0 else { return false }
            let at = find(site)
            if at.here >= 0 { let s = slots[at.here]
                if s.high, s.isManned, !s.pushed {
                    guard s.crew < s.room, let q = seat(s) else { return false }
                    slots[at.here].crew += 1; hang(f, life, i, at.here, q, foot: life.minds[i].post.y); tally.turned += 1; done = true; return true }
                guard s.stage == .left, s.look != .boarded, f.step - s.last > 150 else { return false } }
            else if at.spare < 0 { return false }
            // A climber on his way to the roof is not turned away because the ground floor of the same house is busy.
            let to = p - site.pane.at.xy, near: Float = to.y * site.out.x - to.x * site.out.y < 0 ? -1 : 1
            var side = near, room = seats(f, site, side, from: p)
            if room == 0 { side = -near; room = seats(f, site, side, from: p) }
            guard room != 0 else { return false }
            let k = at.here >= 0 ? at.here : at.spare, ground = life.minds[i].post.y
            take(f, w, i, k, site, foot: stand(f, site, p, ground) ?? SIMD3(p.x, p.y, ground), side: side, seats: room); hang(f, life, i, k, 0, foot: ground); tally.turned += 1; done = true; return true
        }
        return done
    }

    /// Everybody sent to a window goes there, and counts once they are at it.
    private func gather(_ f: Frame, _ w: CrowdWorld) {
        let c = f.c, life = w.life
        for k in 0..<Self.most { slots[k].fists = 0; slots[k].crew = 0; slots[k].wall = 0; slots[k].had = slots[k].taken; slots[k].taken = slots[k].high && holds(f, life, slots[k].lead, k, .hauled) != nil ? 1 : 0 }
        for b in 0..<life.busyCount { let i = Int(life.busy[b])
            if life.isOnWall(f, i), !RoofView.isUp(c.goal[i]) { if let k = slot(life.minds[i]) { cling(f, life, i, k) }; continue }
            guard life.minds[i].act == .window else { continue }
            let k = Int(life.minds[i].target)
            guard k >= 0, k < Self.most, slots[k].serial == life.minds[i].targetGeneration, slots[k].isManned else { life.dismiss(f, i); c.posture[i] = .standing; continue }
            let s = slots[k], n = s.crew; slots[k].crew += 1
            if s.high { approach(f, life, i, k); continue }
            // While somebody is pulled out they give way backwards.
            let back: Float = s.stage == .hauling && s.work > Self.gripped + 10 ? 0.12 : 0, second = n >= Self.abreast, u = second ? Float(n - Self.abreast) * 0.3 - 0.15 : Float((n + 1) % 3 - 1) * 0.24
            let to = SIMD2(s.foot.x - s.out.y * u + s.out.x * (back + (second ? 0.3 : 0)), s.foot.y + s.out.x * u + s.out.y * (back + (second ? 0.3 : 0))) - c.place[i], d = simd_length(to)
            if d > 0.5 { life.order(f, i, to / d * 0.9); f.turn(i, to, 0.3); c.posture[i] = .walking; continue }
            life.order(f, i, d > 0.08 ? to * 1.6 : .zero); f.turn(i, -s.out, 0.4); c.posture[i] = .striking; c.stride[i] &+= 1900
            // The second row pushes and waits for its turn.
            if !second { slots[k].fists += 1 }
            if !second, holds(f, life, s.lead, k, .window) == nil { slots[k].lead = Row(index: Int32(i), generation: c.generation[i]) }
        }
    }

    /// At the foot of the wall, and up it as soon as there is a place.
    private func approach(_ f: Frame, _ life: Life, _ i: Int, _ k: Int) {
        let c = f.c, s = slots[k], to = s.foot.xy - c.place[i], d = simd_length(to)
        if d > 0.5 { life.order(f, i, to / d * 0.9); f.turn(i, to, 0.3); c.posture[i] = .walking; return }
        life.order(f, i, d > 0.08 ? to * 1.6 : .zero); f.turn(i, -s.out, 0.4); c.posture[i] = .standing
        guard d < 0.16, life.onWalls < Life.mostOnWalls * 2 / 3, let q = seat(s) else { return }
        c.place[i] = s.foot.xy; life.onWalls += 1; hang(f, life, i, k, q, foot: c.height[i])
    }

    /// One of those on the wall: counted, moved up into a place that has become free, and busy with the glass or with whoever comes out.
    private func cling(_ f: Frame, _ life: Life, _ i: Int, _ k: Int) {
        let c = f.c; var q = life.minds[i].clock & 3
        if let free = seat(slots[k]), free < q { q = free; life.minds[i].clock = life.minds[i].clock & Self.before | q }
        slots[k].taken |= 1 << q; slots[k].crew += 1; slots[k].wall += 1
        if q == 0, holds(f, life, slots[k].lead, k, .hauled) == nil { slots[k].lead = Row(index: Int32(i), generation: c.generation[i]) }
        guard life.minds[i].clock & Self.there != 0 else { return }
        slots[k].fists += 1
        // Below the sill, arms over it, face to the wall.
        let s = slots[k]
        f.turn(i, -s.out, 0.4); c.posture[i] = .climbing; c.stride[i] &+= q == 2 ? 500 : 1900
    }

    private func leave(_ k: Int, _ step: UInt64) { slots[k].last = step; slots[k].victim = Row(); slots[k].lead = Row(); slots[k].clock = 0; slots[k].stage = .left; if slots[k].look == .whole || slots[k].car != 0 { free(k) } }
    private func free(_ k: Int) { slots[k].stage = .free; slots[k].look = .whole; slots[k].car = 0; slots[k].mover = -1; used -= 1; isUntold = true }

    private func run(_ f: Frame, _ w: CrowdWorld, _ k: Int) {
        let c = f.c, life = w.life; slots[k].clock += 1
        let s = slots[k]
        switch s.stage {
        case .pounded:
            guard s.fists > 0 else { if s.wall > 0 { slots[k].last = f.step } else if f.step - s.last > Self.idle || s.crew == 0 { leave(k, f.step) }; return }
            slots[k].last = f.step
            if s.look == .broken { slots[k].stage = .opening; slots[k].clock = 0; return }
            let car = s.car != 0; if car { w.movers.beat(s.mover, s.fists) }
            // The box of a truck holds out three times as long.
            slots[k].work += !car || !w.movers.isTruck(s.mover) || s.clock % 3 == 0 ? s.fists : 0
            if s.clock % 12 == 0 { w.note(.strike(at: s.site.point(0, 0, s.site.pane.tall / 2), force: 0.3)) }
            if s.look == .whole, s.work >= Self.crack { slots[k].look = .cracked; tally.cracked += 1; shards(w, s, 2); if car { w.movers.show(s.mover, s.flank, .cracked) } }
            if s.look == .cracked { slots[k].boards += s.hands }
            if s.boards >= Self.nailed {
                // Boards across, and a shove for whoever still leans on them.
                slots[k].look = .boarded; tally.boarded += 1
                for b in 0..<life.busyCount { let i = Int(life.busy[b]); if life.minds[i].act == .window, Int(life.minds[i].target) == k, life.minds[i].targetGeneration == s.serial { life.reel(f, i, 24); c.velocity[i] += s.out * 1.2 } }
                // Upstairs the boards are laid and everybody hanging at that window lets go.
                for b in 0..<life.busyCount { let i = Int(life.busy[b]); if life.isOnWall(f, i), !RoofView.isUp(c.goal[i]), Int(life.minds[i].target) == k, life.minds[i].targetGeneration == s.serial { life.drop(f, i, .zero) } }
                leave(k, f.step)
            } else if s.work >= Self.burst, life.cutCount < Life.maxCuts || car {
                if car { w.movers.show(s.mover, s.flank, .broken) } else {
                // A flower box goes with the glass.
                let box = f.solids.isSolid(s.site.point(0.25, -0.15, 0.02)) || f.solids.isSolid(s.site.point(0.25, 0.15, 0.02)), half = s.site.pane.wide / 2 + (box ? 0.12 : 0.03), a = s.site.point(box ? 0.62 : 0.16, -half, box ? -0.32 : 0), b = s.site.point(-Self.recess, half, s.site.pane.tall)
                life.cut(s.site.pane.instance, .box(low: simd_min(a, b), high: simd_max(a, b), char: true)) }
                slots[k].look = .broken; slots[k].stage = .opening; slots[k].clock = 0; tally.burst += 1
                w.note(.strike(at: s.site.point(0, 0, s.site.pane.tall / 2), force: 0.6)); shards(w, s, 9); w.alarm(at: s.foot.xy, fear: 12, noise: 20)
            }
        case .opening:
            // The bricks are cut elsewhere: nobody goes through before the hole is there.
            guard s.clock > 6, s.car != 0 || isOpen(f, s.site) else { if s.clock > 120 { leave(k, f.step) }; return }
            guard let lead = holds(f, life, s.lead, k, s.leading) else { if s.wall == 0 { leave(k, f.step) }; return }
            if s.high, life.minds[lead].clock & Self.there == 0 { return }
            // Nobody at the window to lay hands on: then in to them. Only visitors of the city go in; its own sick are counted at the door.
            if s.car == 0, s.hands == 0, c.home[lead] == Store.none, w.staff[Int(s.site.machine)].inside > 0 {
                send(life, lead, k, .hauled); c.flags[lead].insert(.limp); c.velocity[lead] = .zero; slots[k].stage = .entering; slots[k].clock = 0; tally.entered += 1
            } else { grab(f, w, k, pushed: false) }
        case .hauling: haul(f, w, k)
        case .falling:
            let i = Int(s.victim.index); slots[k].last = f.step
            guard f.c.generation[i] == s.victim.generation, c.flags[i].contains(.alive), c.posture[i] != .dead, s.clock < 400 else { after(f, w, k); return }
            guard c.flags[i].isDisjoint(with: [.airborne, .limp]) else { return }
            let drop = max(0, s.site.pane.at.z - c.height[i]), wait = c.timer[i]
            life.hurt(f, w, i, min(150, Int(40 + drop * 25)), push: .zero, .crush)
            if c.posture[i] != .dead { life.dismiss(f, i); life.minds[i].marks |= Mind.lame; c.posture[i] = .down; c.timer[i] = max(wait, 60) }
            tally.fallen += 1; after(f, w, k)
        case .entering, .leaving:
            guard let i = holds(f, life, s.lead, k, .hauled) else { strand(f, s); leave(k, f.step); return }
            let t = min(1, Float(s.clock) / 34), u = s.stage == .entering ? t : 1 - t
            climb(f, i, s, u)
            guard t >= 1 else { return }
            slots[k].clock = 0; slots[k].last = f.step
            if s.stage == .entering { slots[k].stage = .inside; c.posture[i] = .working; c.height[i] = CrowdWorld.nowhere }
            else if s.high { loosen(f, life, s, k); leave(k, f.step) }
            else { life.dismiss(f, i); c.flags[i].remove(.limp); c.posture[i] = .standing; f.settle(i); leave(k, f.step) }
        case .inside:
            guard let i = holds(f, life, s.lead, k, .hauled) else { strand(f, s); leave(k, f.step); return }
            // Whoever can runs for the door.
            let m = Int(s.site.machine)
            if s.clock % 10 == 1, s.clock < 60, w.relieve(m) { c.fear[w.staff[m].turn] = 255 }
            guard s.clock >= 130 else { return }
            guard isOpen(f, s.site) else { strand(f, s); life.dismiss(f, i); c.flags[i].remove(.limp); c.posture[i] = .standing; f.settle(i); leave(k, f.step); return }
            if !grab(f, w, k, pushed: true) { slots[k].stage = .leaving; slots[k].clock = 0 }
        case .free, .left: break
        }
    }

    private func isOpen(_ f: Frame, _ s: Site) -> Bool { !f.solids.isSolid(s.point(-0.2, 0, 0.3)) && !f.solids.isSolid(s.point(0.02, 0.05, 0.12)) }
    /// Whoever went in and is not to come out by the window any more stands in front of it.
    private func strand(_ f: Frame, _ s: Slot) { let i = Int(s.lead.index); guard i >= 0, f.c.generation[i] == s.lead.generation, f.c.flags[i].contains(.alive), f.c.height[i] < -500 else { return }
        f.c.place[i] = s.foot.xy; f.c.height[i] = s.foot.z }

    /// Whoever still hangs on the wall lets go of it. Whoever was killed up there comes down as well.
    private func loosen(_ f: Frame, _ life: Life, _ s: Slot, _ k: Int) {
        let c = f.c, i = Int(s.lead.index); guard i >= 0, c.generation[i] == s.lead.generation, c.flags[i].contains(.alive), c.height[i] > -500 else { return }
        if c.posture[i] == .dead { if [.entering, .leaving].contains(s.stage), life.minds[i].doll == Store.none, c.height[i] > s.foot.z + 0.6 { c.place[i] = s.foot.xy; c.height[i] = s.foot.z }; return }
        guard holds(f, life, s.lead, k, .hauled) != nil else { return }
        c.place[i] = Self.place(s.site, s.side, 0).xy
        life.dismiss(f, i); c.flags[i].remove(.limp); life.launch(f, i, s.out * 0.9 * f.traits[Int(c.kind[i].rawValue)].mass, 0.3)
    }
    /// Up in front of the wall, then over the sill. `u` from the ground outside to the room.
    private func climb(_ f: Frame, _ i: Int, _ s: Slot, _ u: Float) {
        let c = f.c, up = min(1, u * 1.7), into = max(0, u * 1.7 - 0.7), along = SIMD2(-s.out.y, s.out.x)
        let seat = Self.place(s.site, s.side, 0), far = s.high ? Self.hold : simd_dot(s.foot.xy - s.site.pane.at.xy, s.out)
        let from = s.high ? seat.z : s.foot.z, u0 = s.high ? simd_dot(seat.xy - s.site.pane.at.xy, along) : 0
        let p = s.site.point(far + (-0.24 - far) * into, u0 * (1 - up))
        c.place[i] = p.xy; c.height[i] = from + (s.site.pane.at.z + 0.01 - from) * up; c.posture[i] = .climbing; c.stride[i] &+= 1500; c.velocity[i] = .zero
        f.turn(i, s.stage == .leaving ? s.out : -s.out, 1)
    }

    /// One of those at work inside, drawn by lot, is at the window now.
    @discardableResult private func grab(_ f: Frame, _ w: CrowdWorld, _ k: Int, pushed: Bool) -> Bool {
        let c = f.c, life = w.life, s = slots[k], n = f.rows, from = Int(life.draw(f, Int(s.lead.index), 31) % UInt64(max(1, n)))
        if s.car != 0, w.movers.bodies[s.mover].aboard <= 0 { leave(k, f.step); return false }
        var i = -1, other = -1
        for a in 0..<n { let j = (from + a) % n; if c.posture[j] == .working, c.home[j] == UInt16(s.site.machine), c.flags[j].contains(.alive), c.kind[j] == .civilian { if i < 0 { i = j; if s.car == 0 || w.movers.bodies[s.mover].aboard < 2 { break } } else { other = j; break } } }
        if s.car != 0, let h = w.movers.guest(f, s.mover) { i = h }     // Whoever hid in there, and nobody else.
        guard i >= 0, life.minds[i].generation == c.generation[i] else { if !pushed { leave(k, f.step) }; return false }
        // Whoever sits in a car is one of the residents, known by row from the moment hands are laid on them. The second gets out on the far side and runs.
        if s.car != 0 { w.movers.take(s.mover); if other >= 0 { _ = w.movers.flee(f, w, s.mover, s.flank, other) } }
        pull(f, life, k, i, pushed: pushed); return true
    }

    /// From here on only the opening counts: where it is, which way it faces and how high its sill lies. What it is an opening of does not.
    private func pull(_ f: Frame, _ life: Life, _ k: Int, _ i: Int, pushed: Bool) {
        let c = f.c, s = slots[k]
        send(life, i, k, .hauled); life.minds[i].grip = 0
        c.flags[i] = [.alive, .limp, .ordered]; c.goal[i] = Store.none; c.seat[i] = Seat.none; c.fear[i] = 255
        let p = s.site.point(-0.2); c.place[i] = p.xy; c.height[i] = p.z + 0.01; c.posture[i] = .grabbed; f.turn(i, s.out, 1)
        slots[k].victim = Row(index: Int32(i), generation: c.generation[i]); slots[k].pushed = pushed; slots[k].stage = .hauling; slots[k].clock = 0; slots[k].work = Self.gripped
    }

    /// Hands outside against hands inside. Without hands outside, the people inside win.
    private func haul(_ f: Frame, _ w: CrowdWorld, _ k: Int) {
        let c = f.c, life = w.life, s = slots[k]; slots[k].last = f.step
        guard let i = holds(f, life, s.victim, k, .hauled) else { after(f, w, k); return }
        let friends = max(0, s.hands - 1)
        if s.work >= Self.over { slots[k].work += 2 }       // Past the edge there is no holding on.
        else if s.pushed { slots[k].work += 2 }
        else if s.fists == 0 { slots[k].work -= 3 }
        else { slots[k].work += max(-2, min(2, 2 * (s.fists - friends))) - (s.clock > 180 ? 2 : 0) }
        let work = slots[k].work
        guard work > 0 else { life.dismiss(f, i); w.goIn(i); if s.car != 0 { w.movers.back(s.mover) }; tally.saved += 1; after(f, w, k); return }
        let u = Float(work - Self.gripped) / Float(Self.over - Self.gripped), fall = min(1, max(0, Float(work - Self.over) / Float(Self.landed - Self.over)))
        // Out past whoever hangs beside the window, on the other side of it.
        let off = s.high && !s.pushed ? -0.08 * s.side : 0, away = SIMD2(-s.out.y, s.out.x) * off * 5
        if s.high, work >= Self.over {
            // Nothing below but the street.
            tally.hauled += 1; let q = s.site.point(Self.hold + 0.06, off); c.place[i] = q.xy; c.height[i] = q.z
            life.dismiss(f, i); c.flags[i] = .alive; c.posture[i] = .down; life.launch(f, i, (s.out * 1.2 + away) * f.traits[Int(c.kind[i].rawValue)].mass, 0.4)
            slots[k].stage = .falling; slots[k].clock = 0; return
        }
        let end = landing(s), p = s.site.point(max(-0.22, -0.2 + 0.4 * min(1, u)), off).xy, sill = s.site.pane.at.z + 0.01
        c.place[i] = p + (end - p) * fall; c.height[i] = sill + (s.foot.z - sill) * fall * fall; c.velocity[i] = .zero
        // Nobody stands up in a car: head and arms come first, the legs are still inside.
        c.posture[i] = u > 0.3 || s.car != 0 ? .crawling : .grabbed; c.stride[i] &+= 2600; f.turn(i, s.out + away, 0.5)
        guard work >= Self.landed else { return }
        // Outside, and from here on like anybody else who is pulled down in the street.
        if s.car != 0 { w.movers.tear(s.mover, s.flank) }
        tally.hauled += 1; c.place[i] = end; c.height[i] = s.foot.z; c.flags[i] = [.alive, .ordered]
        life.minds[i].act = .held; life.minds[i].clock = 0; life.minds[i].stoop = 0; life.minds[i].grip = 0; life.minds[i].marks |= Mind.pinned; c.posture[i] = .pinned
        w.note(.strike(at: SIMD3(end.x, end.y, s.foot.z + 0.1), force: 0.4)); f.settle(i)
        if let j = holds(f, life, s.lead, k, .window), simd_distance(c.place[i], c.place[j]) < Life.hold { life.watch(f, j, i); life.begin(f, j, .grabbing, Life.bite); life.minds[i].grip = 1 }
        after(f, w, k)
    }
    private func landing(_ s: Slot) -> SIMD2<Float> { s.foot.xy }
    /// The one inside comes out after them.
    private func after(_ f: Frame, _ w: CrowdWorld, _ k: Int) {
        if slots[k].pushed { slots[k].pushed = false; slots[k].victim = Row(); slots[k].stage = .leaving; slots[k].clock = 0 } else { leave(k, f.step) } }

    private func shards(_ w: CrowdWorld, _ s: Slot, _ n: Int) {
        let out = SIMD3(s.out.x, s.out.y, 0)
        for a in 0..<n { let r = w.keyed.bits(a, s.serial, w.stepCount, .stumble)
            w.note(.impact(at: s.site.point(0.03, (Keyed.unit(r) - 0.5) * s.site.pane.wide * 0.9, (0.1 + 0.8 * Keyed.unit(r << 24)) * s.site.pane.tall), normal: out, along: -out, stuff: .glass)) }
    }

    // MARK: Who goes to which

    /// One in eight of the infected at a time: with nobody to go for in the street, is there a window with people behind it?
    private func claim(_ f: Frame, _ w: CrowdWorld) {
        let c = f.c, life = w.life; var i = Int(f.step & 7)
        while i < f.rows {
            defer { i += 8 }
            guard c.flags[i].contains(.alive), c.kind[i] == .zombie || c.kind[i] == .runner, life.minds[i].act == .none, life.minds[i].marks & (Mind.legs | Mind.arms) == 0,
                  c.flags[i].isDisjoint(with: [.airborne, .stray, .limp, .fighting]), c.posture[i] != .down, c.posture[i] != .rising, c.posture[i] != .dead else { continue }
            let p = c.place[i], z = c.height[i]
            guard life.draw(f, i, 30) % 3 == 0 else { continue }
            // One in four looks up first, and so does everybody where the ground floor has no windows.
            let luck = life.draw(f, i, 33), up = luck & 3 == 0
            let car = w.movers.prey(p, z), n = car != nil ? nil : up ? book.nearest(p, z, high: true, luck: Int(luck >> 8 & 3)) ?? book.nearest(p, z) : book.nearest(p, z) ?? book.nearest(p, z, high: true, luck: Int(luck >> 8 & 3))
            guard car != nil || n != nil else { continue }
            let site: Site
            if let car { guard let at = w.movers.index(car.id), let m = lot(w, car.id) else { continue }; site = Site(pane: w.movers.pane(at, car.side), machine: Int32(m)) } else { site = book.sites[n!] }
            let m = Int(site.machine); guard m < w.staff.count, w.staff[m].inside > 0 else { continue }
            let (here, spare, house) = find(site, car), tall = car == nil && site.pane.at.z > z + Self.upstairs
            // Where others are at it already there is a gap to push into: better than a window alone.
            if car == nil { let hall = site.machine; if let k = (0..<Self.most).first(where: { k in let s = slots[k]; return s.isManned && s.car == 0 && s.high == tall && !s.pushed && s.crew < s.room && s.site.machine == hall && abs(s.foot.z - z) < 0.6 && simd_distance(s.foot.xy, p) < Self.near }),
                f.solids.trace(from: SIMD3(p.x, p.y, z + 0.42), to: SIMD3(slots[k].foot.x, slots[k].foot.y, slots[k].foot.z + 0.42)) == nil { slots[k].crew += 1; go(f, life, i, k); continue } }
            if here >= 0 { let s = slots[here]
                if s.isManned, !s.pushed, s.crew < s.room { slots[here].crew += 1; go(f, life, i, here); continue }
                guard s.stage == .left, s.look != .boarded, house < Self.perHouse, f.step - s.last > 150 else { continue } }
            else if spare < 0 || house >= Self.perHouse { continue }
            guard !isPreyed(f, life, i), let foot = stand(f, site, p, z) else { continue }
            let high = car == nil && site.pane.at.z > foot.z + Self.upstairs; var side: Float = luck >> 12 & 1 == 0 ? 1 : -1, room: UInt8 = 0
            if high { guard life.onWalls < Life.mostOnWalls * 2 / 3 else { continue }
                room = seats(f, site, side, from: foot.xy); if room == 0 { side = -side; room = seats(f, site, side, from: foot.xy) }; guard room != 0 else { continue } }
            let k = here >= 0 ? here : spare
            take(f, w, i, k, site, foot: foot, side: side, seats: room)
            if let car { slots[k].car = car.id; slots[k].flank = car.side; slots[k].mover = w.movers.index(car.id)!; slots[k].look = w.movers.bodies[slots[k].mover].wear[car.side]; slots[k].work = slots[k].look == .cracked ? Self.crack : 0; slots[k].hands = 0 }
            go(f, life, i, k)
        }
    }
    /// The slot a window has already, a free one, and how many are busy at the same building.
    private func find(_ site: Site, _ car: (id: InstanceID, side: Int)? = nil) -> (here: Int, spare: Int, house: Int) {
        var here = -1, spare = -1, house = 0
        for k in 0..<Self.most { let s = slots[k]
            if s.stage == .free { if spare < 0, s.told == .whole { spare = k }; continue }
            if let car { if s.car == car.id, s.flank == car.side { here = k }; continue }
            guard s.car == 0 else { continue }
            if s.site.pane.at == site.pane.at { here = k }; if s.isBusy, s.site.machine == site.machine { house += 1 } }
        return (here, spare, house)
    }
    /// A window becomes somebody's.
    private func take(_ f: Frame, _ w: CrowdWorld, _ i: Int, _ k: Int, _ site: Site, foot: SIMD3<Float>, side: Float, seats: UInt8) {
        let life = w.life, here = slots[k].stage == .free ? -1 : k, high = seats != 0, serial = slots[k].serial &+ 1
        if here < 0 { let told = slots[k].told; slots[k] = Slot(site: site, told: told); slots[k].site.pane.sill = site.pane.at.z - foot.z; used += 1 }
        slots[k].serial = serial; slots[k].foot = foot; slots[k].stage = .pounded; slots[k].clock = 0; slots[k].last = f.step; slots[k].crew = 1; slots[k].boards = 0; slots[k].pushed = false; slots[k].high = high; slots[k].side = side; slots[k].seats = seats; slots[k].had = 0; slots[k].taken = 0
        slots[k].work = slots[k].look == .cracked ? Self.crack : 0; slots[k].lead = Row(); slots[k].victim = Row()
        // How many of those inside are near enough to lend a hand.
        slots[k].hands = Int32(life.draw(f, i, 32) % UInt64(1 + min(8, w.staff[Int(site.machine)].inside / 5)) / (high ? 3 : 1))
    }
    private func go(_ f: Frame, _ life: Life, _ i: Int, _ k: Int) { send(life, i, k, .window); life.order(f, i, .zero) }

    /// Which building the people in a car belong to: always the same one for one car, or the next with anybody inside.
    private func lot(_ w: CrowdWorld, _ car: InstanceID) -> Int? {
        let n = w.staff.count; guard n > 0 else { return nil }; let from = Int(Keyed.mix(car) % UInt64(n))
        for a in 0..<n where w.staff[(from + a) % n].inside > 0 { return (from + a) % n }
        return nil
    }

    /// Somebody in the street is nearer.
    private func isPreyed(_ f: Frame, _ life: Life, _ i: Int) -> Bool { var found = false
        f.grid.near(f.c.place[i], 1.6) { j in found = Life.isPerson(f.c.kind[j]) && life.side(f, j) != 1 && !f.c.flags[j].contains(.limp) && abs(f.c.height[j] - f.c.height[i]) < 0.6; return !found }
        return found }
    /// Ground to stand on in front of it, as near as the ledges let one, and nothing in between.
    private func stand(_ f: Frame, _ s: Site, _ p: SIMD2<Float>, _ z: Float) -> SIMD3<Float>? {
        for d: Float in [0.42, 0.52, 0.64, 0.76] {
            let q = s.point(d).xy, n = f.ground.node(f.ground.cellOf(q), z); guard n >= 0 else { continue }
            let g = Float(f.ground.z[n]), high = s.pane.at.z > g + Self.upstairs; guard s.pane.at.z > g + 0.02, high || s.pane.at.z < g + 0.9, f.ground.clearance(q, g).d >= Frame.room else { continue }
            // Straight up along the wall, with no balcony or flower box in the way.
            if high { for q in [q, s.point(Self.hold).xy] where f.solids.trace(from: SIMD3(q.x, q.y, g + 0.5), to: SIMD3(q.x, q.y, s.pane.at.z + 0.5)) != nil { return nil } }
            return f.solids.trace(from: SIMD3(p.x, p.y, z + 0.42), to: SIMD3(q.x, q.y, g + 0.42)) == nil ? SIMD3(q.x, q.y, g) : nil }
        return nil
    }

    // MARK: Whole again

    /// A broken window that is still in use, or was a moment ago: the building is not mended over somebody's head.
    func isKept(_ instance: InstanceID, _ step: UInt64) -> Bool {
        guard used > 0 else { return false }
        for k in 0..<Self.most where slots[k].stage != .free && slots[k].look == .broken && slots[k].site.pane.instance == instance { if slots[k].isBusy || step - slots[k].last <= Self.rest { return true } }
        return false
    }

    private func tend(_ f: Frame, _ w: CrowdWorld, _ k: Int) {
        let s = slots[k]; guard s.stage == .left, s.car == 0 else { return }
        // The wall was mended, or the building is another one now.
        if s.look == .broken, f.solids.isSolid(s.site.point(-0.2, 0, 0.3)) { if f.step - s.last > 90 { free(k) }; return }
        guard f.step - s.last > Self.rest else { return }
        if s.look != .broken { free(k); return }
        // In a measured fight whoever mends the walls does this too; if it was forgotten there, it is done here.
        guard !isKept(s.site.pane.instance, f.step), !w.sides.isAwake || f.step - s.last > Self.rest + 2 * Sides.patience, w.life.cutCount < Life.maxCuts else { return }
        w.life.cut(s.site.pane.instance, .restore(fraction: 1))
    }

    /// Nobody stays on a wall or halfway through a window: before time is skipped, and when the theatre is over.
    func release(_ f: Frame, _ w: CrowdWorld) {
        for i in 0..<f.rows where f.c.flags[i].contains(.alive) && w.life.minds[i].act == .climb { let p = f.c.place[i]
            if RoofView.isUp(f.c.goal[i]) { f.c.goal[i] = Store.none }
            f.c.height[i] = f.solids.support([p.x, p.y, f.c.height[i] + 0.3]).z; f.c.flags[i].remove(.limp); f.c.posture[i] = .standing; w.life.dismiss(f, i); f.settle(i) }
        guard used > 0 else { return }
        for k in 0..<Self.most where slots[k].isBusy { drop(f, w, k) }
    }
    private func drop(_ f: Frame, _ w: CrowdWorld, _ k: Int) { let s = slots[k]
            if let i = holds(f, w.life, s.victim, k, .hauled) { w.life.dismiss(f, i); w.goIn(i); if s.car != 0, let m = w.movers.index(s.car) { w.movers.back(m) } }
            if let i = holds(f, w.life, s.lead, k, .hauled) { f.c.place[i] = s.foot.xy; f.c.height[i] = s.foot.z; f.c.flags[i].remove(.limp); f.c.posture[i] = .standing; w.life.dismiss(f, i); f.settle(i) }
            leave(k, f.step) }
    /// All of it whole at once.
    func mend(_ w: CrowdWorld) {
        guard used > 0 else { return }
        for k in 0..<Self.most where slots[k].look == .broken { let id = slots[k].site.pane.instance
            if !(0..<k).contains(where: { slots[$0].look == .broken && slots[$0].site.pane.instance == id }) { w.life.cut(id, .restore(fraction: 1)) } }
        for k in 0..<Self.most where slots[k].stage != .free { free(k) }
    }
}

private extension SIMD3<Float> { @inline(__always) var xy: SIMD2<Float> { SIMD2(x, y) } }

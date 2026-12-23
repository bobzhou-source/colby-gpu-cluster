import simd
import VoxelEngine

/// The two sides the scheduler puts on the field. A zombie is a gigabyte some job holds and does not use; a soldier is a gigabyte
/// a job is waiting for. Fighting never changes how many there are: whoever falls lies there for a while and then gets up again
/// where its side starts from. Only a change in what was measured makes one go for good.
final class Sides {
    /// Above this many a side, one body stands for several gigabytes.
    static let most = 6000
    /// How many come up in one step.
    static let pour = 40
    /// Steps a wall is left alone before it is made whole again, and how long someone in the gap can hold that up.
    static let calm: UInt64 = 600, patience: UInt64 = 1800

    /// One job's bodies on one machine, or in the camp when `machine` is negative.
    struct Group {
        var job: UInt64, machine: Int32, mine: Bool, gigabytes = 0
        /// Bodies there ought to be, and bodies there are, the fallen among them.
        var want = 0, have = 0
        /// How far from the source the next one may come up. Grows while the ground there is full.
        var wide: Float = 5
        var isHorde: Bool { machine >= 0 }
    }
    private struct Wound { var instance: InstanceID, low, high: SIMD3<Float>, last: UInt64 }

    static let none = UInt16.max
    private(set) var groups: [Group] = []
    /// By row: which group it belongs to, as long as the generation is still the same.
    private let member: UnsafeMutablePointer<UInt16>, stamp: UnsafeMutablePointer<UInt32>, capacity: Int
    private(set) var hordeScale = 1, campScale = 1
    private var held: [Truth.Held] = [], waiting: [Truth.Waiting] = [], ended: [Truth.Ended] = [], shown: [UInt64] = [], machines: [UInt32] = []
    private var wounds: [Wound] = []
    /// Where the soldiers gather, the way there, and the way to where the horde is thickest.
    private(set) var camp: SIMD3<Float>?
    private(set) var quarry: GoalID?
    private var home: GoalID?, thick: [SIMD3<Float>] = [], others: [SIMD3<Float>] = []
    private(set) var hordeCount = 0, campCount = 0
    /// While jobs are held: the doors the horde comes out of, and where the soldiers come up around them. Until the way to the doors
    /// is known the posts are still being chosen, for `patience` steps at most.
    private var doors: [SIMD3<Float>] = [], choosing = 0, looked = 0; private(set) var posts: [SIMD3<Float>] = []
    /// Ground found for posts so far. It is looked for over several steps, `glances` places in each.
    private var ground: [(at: SIMD3<Float>, door: Int, cost: Float)] = []; private static let glances = 32
    /// Roofs and places on them with a view of the doors.
    var lookouts: [SIMD2<UInt16>] = []
    static let ring: ClosedRange<Float> = 25...40, longest = 40
    /// The city was out of sight: whoever is still far from the fight is there when it is seen again.
    private var unseen = false, moved = false
    /// Something measured has been on the field: from then on walls are looked after.
    private(set) var isAwake = false

    init(capacity: Int) {
        self.capacity = capacity; member = .allocate(capacity: capacity); stamp = Life.zeroed(capacity)
        member.initialize(repeating: Self.none, count: capacity)
        groups.reserveCapacity(64); shown.reserveCapacity(256); doors.reserveCapacity(16); posts.reserveCapacity(32); lookouts.reserveCapacity(48); ground.reserveCapacity(8 * 24 * 4); wounds.reserveCapacity(64); thick.reserveCapacity(16); others.reserveCapacity(16)
    }
    deinit { member.deallocate(); stamp.deallocate() }
    var bytes: Int { capacity * 6 }

    @inline(__always) func group(_ i: Int, _ generation: UInt32) -> Int? { stamp[i] == generation && member[i] != Self.none ? Int(member[i]) : nil }
    private func join(_ c: Columns, _ i: Int, _ g: Int) { member[i] = UInt16(g); stamp[i] = c.generation[i] }

    func fold(_ hash: UInt64, rows: Int) -> UInt64 {
        guard isAwake else { return hash }
        return WorldSim.fold(WorldSim.fold(hash ^ UInt64(hordeCount) << 32 ^ UInt64(campCount), member, rows * 2), stamp, rows * 4)
    }

    // MARK: What was measured

    /// Once a step, after the machines are known.
    func tend(_ w: CrowdWorld, _ truth: Truth) {
        if truth.held != held || truth.waiting != waiting || truth.machines.count != machines.count || !zip(truth.machines, machines).allSatisfy({ $0.id == $1 }) { muster(truth) }
        if truth.ended != ended { ended = truth.ended; for e in ended where !shown.contains(e.job) { burst(w, e) } }
        guard isAwake else { return }
        count(w)
        for g in groups.indices where groups[g].have > groups[g].want { dismiss(w, g) }
        if moved || doors.isEmpty && groups.contains(where: { $0.isHorde && $0.want > 0 }) { moved = false; surround(w) }
        if choosing > 0 { choosing -= 1; if truth.reduceMotion || choosing == 0 || looked > 0 || w.paths.isReady(quarry!, .person) { choosing = choose(w, truth.reduceMotion ? .max : Self.glances) ? 0 : 1 } }
        if unseen { arrive(w) }
        fill(w, atOnce: truth.reduceMotion)
        if w.stepCount % 300 == 7, choosing == 0 { track(w) }
        mend(w)
    }

    /// Bodies are dealt out so that the sum is exact at any scale.
    private func muster(_ truth: Truth) {
        held = truth.held; waiting = truth.waiting; machines = truth.machines.map(\.id); moved = true
        for g in groups.indices { groups[g].want = 0; groups[g].gigabytes = 0 }
        func add(_ job: UInt64, _ machine: Int32, _ mine: Bool, _ gigabytes: Int, _ bodies: Int) {
            guard gigabytes > 0 else { return }
            var g = groups.firstIndex { $0.job == job && $0.machine == machine && ($0.want > 0 || $0.have > 0 || $0.gigabytes > 0) }
            if g == nil { g = groups.firstIndex { $0.want == 0 && $0.have == 0 && $0.gigabytes == 0 }; if let k = g { groups[k] = Group(job: job, machine: machine, mine: mine) } }
            if g == nil { guard groups.count < Int(Self.none) else { return }; groups.append(Group(job: job, machine: machine, mine: mine)); g = groups.count - 1 }
            groups[g!].mine = mine; groups[g!].want += bodies; groups[g!].gigabytes += gigabytes
        }
        // A job on a machine the city does not have has nowhere to rise.
        let rising = held.compactMap { h in machines.firstIndex(of: h.machine).map { (h, Int32($0)) } }
        func scale(_ total: Int) -> Int { max(1, (total + Self.most - 1) / Self.most) }
        hordeScale = scale(rising.reduce(0) { $0 + max(0, $1.0.gigabytes) }); campScale = scale(waiting.reduce(0) { $0 + max(0, $1.gigabytes) })
        var sum = 0
        for (h, k) in rising { let n = max(0, h.gigabytes); add(h.job, k, h.mine, n, (sum + n) / hordeScale - sum / hordeScale); sum += n }
        sum = 0
        for s in waiting { let n = max(0, s.gigabytes); add(s.job, -1, s.mine, n, (sum + n) / campScale - sum / campScale); sum += n }
        if groups.contains(where: { $0.want > 0 }) { isAwake = true }
    }

    // MARK: Around the horde

    /// The doors with the most behind them. Other doors than before: other posts.
    private func surround(_ w: CrowdWorld) {
        var behind: [(at: SIMD3<Float>, count: Int)] = []
        for g in groups.indices where groups[g].isHorde && groups[g].want > 0 { guard let at = source(w, g) else { continue }
            if let k = behind.firstIndex(where: { $0.at == at }) { behind[k].count += groups[g].want } else { behind.append((at, groups[g].want)) } }
        behind.sort { ($0.count, $0.at.x, $0.at.y) > ($1.count, $1.at.x, $1.at.y) }
        let now = behind.prefix(16).map(\.at); guard now != doors else { return }
        doors = now; posts.removeAll(keepingCapacity: true); choosing = 0; looked = 0; ground.removeAll(keepingCapacity: true); comeDown(w); lookOut(w, doors)
        guard !doors.isEmpty else { return }
        choosing = Self.longest; thick.removeAll(keepingCapacity: true); thick += doors
        if let quarry { w.paths.move(quarry, to: doors) } else { quarry = w.paths.goal(doors) }
        w.paths.prepare(quarry!, .person)
    }

    /// Open ground 25 to 40 units from a door and no nearer to any other, a short walk away on the same land, on as many sides of
    /// it as there are; where the door can be seen from first. Every place asks the bricks and walks the whole way, so a step looks
    /// at a few; true when all have been looked at and the posts are chosen.
    private func choose(_ w: CrowdWorld, _ most: Int) -> Bool {
        guard let quarry else { return true }
        let known = w.paths.isReady(quarry, .person), v = w.footing.view, soldiers = groups.reduce(0) { $0 + ($1.isHorde ? 0 : $1.want) }
        let places = min(8, doors.count) * 24 * 4; var left = most
        while looked < places, left > 0 {
            let d = looked / 96, door = doors[d], a = Float(looked / 4 % 24) * .pi / 12, far = 26 + Float(looked & 3) * 3.5, q = SIMD2(door.x, door.y) + SIMD2(cos(a), sin(a)) * far
            looked += 1
            // What costs little is asked first.
            guard doors.allSatisfy({ simd_distance(SIMD2($0.x, $0.y), q) >= Self.ring.lowerBound }) else { continue }
            let middle = v.node(v.cellOf(q), door.z); guard middle >= 0 else { continue }
            var room = 0
            for t in 0..<8 { let b = Float(t) * .pi / 4, s = q + SIMD2(cos(b), sin(b)) * 2.5, n = v.node(v.cellOf(s), Float(v.z[middle])); if n >= 0, v.clear[n] >= 90 { room += 1 } }
            guard room >= 5 else { continue }
            left -= 1
            guard let p = outside(w, q, door.z), w.paths.portals.connected(p, door, .person) else { continue }
            var cost = far; if known { guard let way = w.paths.distance(from: p, goal: quarry, size: .person), way < 75 else { continue }; cost = way }
            if w.solids.trace(from: p + SIMD3(0, 0, 0.6), to: door + SIMD3(0, 0, 0.6)) != nil { cost += 10 }
            ground.append((p, d, cost))
        }
        guard looked == places else { return false }
        let most = max(3, min(24, (soldiers + 23) / 24)); var taken = Array(repeating: 0, count: doors.count)
        while posts.count < most, !ground.isEmpty {
            var best = -1, worth = Float.infinity
            for k in ground.indices {
                var c = ground[k].cost + Float(taken[ground[k].door]) * 6
                for p in posts { c += 3 * max(0, 16 - simd_distance(p, ground[k].at)) }
                if c < worth { worth = c; best = k }
            }
            let o = ground.remove(at: best)
            guard !posts.contains(where: { simd_distance($0, o.at) < 5 }), !known || isDry(w, o.at, quarry) else { continue }
            posts.append(o.at); taken[o.door] += 1
        }
        looked = 0; ground.removeAll(keepingCapacity: true); return true
    }
    /// Ground under the open sky, and no water there.
    private func outside(_ w: CrowdWorld, _ q: SIMD2<Float>, _ z: Float) -> SIMD3<Float>? {
        let v = w.footing.view, n = v.node(v.cellOf(q), z); guard n >= 0, v.clear[n] >= 90 else { return nil }
        let p = SIMD3(q.x, q.y, Float(v.z[n])); guard w.solids.water(at: q) == nil, w.solids.trace(from: p + SIMD3(0, 0, 0.6), to: p + SIMD3(0, 0, 25)) == nil else { return nil }
        return p
    }
    /// No bridge on the way: the walk to the horde stays on this land.
    private func isDry(_ w: CrowdWorld, _ from: SIMD3<Float>, _ goal: GoalID) -> Bool {
        let f = w.frame; var p = SIMD2(from.x, from.y), z = from.z
        for _ in 0..<160 {
            guard let way = f.way(p, z, goal) else { return false }; if way == .zero { return true }
            p += way * 0.5; if doors.contains(where: { simd_distance(SIMD2($0.x, $0.y), p) < 2 }) { return true }
            let n = f.ground.node(f.ground.cellOf(p), z); guard n >= 0 else { return true }; z = Float(f.ground.z[n])
            if w.solids.water(at: p) != nil { return false }
        }
        return true
    }

    /// Nobody was looking.
    func reopen() { unseen = true }
    /// Soldiers far from every door change places with new ones at the posts.
    private func arrive(_ w: CrowdWorld) {
        guard choosing == 0 else { return }; unseen = false
        guard !posts.isEmpty else { return }
        let c = w.store.columns
        for i in 0..<w.store.rows where c.flags[i].contains(.alive) && c.posture[i] != .dead {
            guard let g = group(i, c.generation[i]), !groups[g].isHorde, doors.allSatisfy({ simd_distance(SIMD2($0.x, $0.y), c.place[i]) > 48 }) else { continue }
            w.life.letGo(w.frame, i); _ = replace(w, i, g)
        }
    }

    private func count(_ w: CrowdWorld) {
        let c = w.store.columns; hordeCount = 0; campCount = 0
        for g in groups.indices { groups[g].have = 0 }
        for i in 0..<w.store.rows where c.flags[i].contains(.alive) { if let g = group(i, c.generation[i]) { groups[g].have += 1 } }
        for g in groups { if g.isHorde { hordeCount += g.have } else { campCount += g.have } }
    }

    /// Fewer were measured. Zombies drop where they stand and do not get up; soldiers whose job has its room are gone.
    private func dismiss(_ w: CrowdWorld, _ g: Int) {
        let f = w.frame, c = f.c, life = w.life
        // Those already on the ground go first.
        for lying in [true, false] {
            var i = f.rows - 1
            while i >= 0, groups[g].have > groups[g].want {
                defer { i -= 1 }
                guard c.flags[i].contains(.alive), group(i, c.generation[i]) == g, (c.posture[i] == .dead) == lying else { continue }
                member[i] = Self.none; groups[g].have -= 1
                if groups[g].isHorde { hordeCount -= 1; if !lying { life.fell(f, w, i, push: .zero) } }
                else { campCount -= 1; if !lying { life.letGo(f, i); w.remove(f.id(i)) } }
            }
        }
    }

    // MARK: Coming up

    private func source(_ w: CrowdWorld, _ g: Int) -> SIMD3<Float>? {
        let k = Int(groups[g].machine); guard k >= 0 else { return camp }
        guard k < w.staff.count, w.staff[k].door >= 0 else { return nil }
        return w.spots[w.staff[k].door].at
    }

    private func fill(_ w: CrowdWorld, atOnce: Bool) {
        if campCount == 0, let at = camp, !stands(w, at) { camp = nil }
        if camp == nil, groups.contains(where: { !$0.isHorde && $0.want > 0 }) { pitch(w) }
        var left = atOnce ? 2 * Self.most : Self.pour
        for g in groups.indices where groups[g].have < groups[g].want && (groups[g].isHorde || choosing == 0) {
            var misses = 0
            while groups[g].have < groups[g].want, left > 0, misses < (atOnce ? 64 : 12) {
                left -= 1
                if raise(w, g, like: nil, again: misses) { groups[g].have += 1; if groups[g].isHorde { hordeCount += 1 } else { campCount += 1 } } else { misses += 1 }
            }
        }
    }

    /// One more of this group at its source. `like`: the fallen body it takes over from. `again`: how often there was no room this step.
    private func raise(_ w: CrowdWorld, _ g: Int, like old: Int?, again: Int = 0) -> Bool {
        guard var at = source(w, g) else { return false }
        let c = w.store.columns, r = w.keyed.bits(w.store.live, UInt32(g), w.stepCount, .turn), horde = groups[g].isHorde; var wide = groups[g].wide
        // Squad by squad to the next post; the risen, and whoever found his post full, to any.
        if !horde, !posts.isEmpty { at = posts[(old != nil || again > 0 ? Int(r >> 40) &+ again : campCount / 8) % posts.count]; wide = min(wide, 8) }
        let kind = old.map { c.kind[$0] } ?? (horde ? (Keyed.unit(r) < 0.12 ? .runner : .zombie) : (r % 9 == 4 ? .heavy : .rifle))
        guard let id = (horde ? nil : post(w, kind, r)) ?? w.spawn(kind, near: at, spread: wide, room: 5.5, again: again) else { groups[g].wide = min(60, groups[g].wide + 0.5); return false }
        // Known to the fight at once: it may be told to go before anyone has looked round.
        let i = Int(id.index); join(c, i, g); w.life.greet(w.frame, i)
        if let old { c.look[i] = c.look[old] }
        if horde { c.posture[i] = .rising; c.timer[i] = 18 } else if let horde = thick.min(by: { simd_distance_squared($0, at) < simd_distance_squared($1, at) }) {
            let to = SIMD2(horde.x, horde.y) - c.place[i]; if simd_length_squared(to) > 1 { w.frame.turn(i, to, 1) }
        }
        return true
    }

    /// A fallen body of ours has lain long enough: it is up again at its own side in the same step. False while there is no room.
    func replace(_ w: CrowdWorld, _ i: Int, _ g: Int) -> Bool {
        guard raise(w, g, like: i) else { return false }
        member[i] = Self.none; w.remove(w.store.id(i)); return true
    }

    private func stands(_ w: CrowdWorld, _ p: SIMD3<Float>) -> Bool { let v = w.footing.view, n = v.node(v.cellOf([p.x, p.y]), p.z); return n >= 0 && v.clear[n] >= 90 }

    /// The camp: a street as far from every door as can be, from where one can walk to as many of them as possible.
    private func pitch(_ w: CrowdWorld) {
        let doors = w.staff.compactMap { $0.door >= 0 ? w.spots[$0.door].at : nil }; guard !doors.isEmpty else { return }
        var worth: (Int, Float) = (0, 0)
        for p in w.streetPoints where stands(w, p) {
            var ways = 0, near = Float.infinity
            for d in doors { if w.paths.portals.connected(p, d, .person) { ways += 1 }; near = min(near, simd_distance(p, d)) }
            if ways > 0, (ways, near) > worth { worth = (ways, near); camp = p }
        }
        guard let camp else { return }
        if let home { w.paths.move(home, to: [camp]) } else { home = w.paths.goal([camp]); w.paths.prepare(home!, .person) }
    }

    // MARK: Marching

    /// Every ten seconds: where is the horde thickest? The way there is worked out anew only when it has moved on.
    private func track(_ w: CrowdWorld) {
        guard hordeCount > 0, campCount > 0 else { return }
        let life = w.life, f = w.frame, map = life.map; swap(&thick, &others); thick.removeAll(keepingCapacity: true)
        while thick.count < 16 {
            var best = -1, most = 0
            for k in 0..<map.width * map.depth { let n = Int(map.count[k].y); if n > most {
                let p = map.low + (SIMD2(Float(k % map.width), Float(k / map.width)) + 0.5) * Life.mapCell
                if !thick.contains(where: { simd_distance(SIMD2($0.x, $0.y), p) < 12 }) { most = n; best = k } } }
            guard best >= 0, most * 8 >= (thick.isEmpty ? 0 : 8) else { break }
            let p = map.low + (SIMD2(Float(best % map.width), Float(best / map.width)) + 0.5) * Life.mapCell; var at: SIMD3<Float>?
            f.grid.near(p, Life.mapCell / 2 - 0.01) { j in
                guard f.traits[Int(f.c.kind[j].rawValue)].infected, f.c.flags[j].isDisjoint(with: [.limp, .stray, .airborne]) else { return true }
                at = SIMD3(f.c.place[j].x, f.c.place[j].y, f.c.height[j]); return false
            }
            guard let at else { break }
            thick.append(at)
        }
        guard !thick.isEmpty else { swap(&thick, &others); return }
        if let quarry {
            // Still about the same places: the old way will do.
            if thick.allSatisfy({ p in others.contains { simd_distance($0, p) < 14 } }) { swap(&thick, &others); return }
            w.paths.move(quarry, to: thick)
        } else { quarry = w.paths.goal(thick); w.paths.prepare(quarry!, .person) }
    }

    /// Where a squad with nobody in its sights goes next, four units at most and in plain sight; nil: it is where it ought to be.
    func march(_ f: Frame, from at: SIMD2<Float>, _ z: Float, _ isFree: (SIMD2<Float>) -> Bool) -> SIMD2<Float>? {
        guard let goal = hordeCount > 0 ? quarry : home, let camp else { return nil }
        if hordeCount == 0, simd_distance(at, SIMD2(camp.x, camp.y)) < 6 + Float(campCount).squareRoot() * 0.8 { return nil }
        var p = at, h = z, best: SIMD2<Float>?
        for k in 1...8 {
            guard let way = f.way(p, h, goal), way != .zero else { break }
            p += way * 0.5; let n = f.ground.node(f.ground.cellOf(p), h); guard n >= 0 else { break }
            h = Float(f.ground.z[n])
            if k & 1 == 0 { guard isFree(p) else { break }; best = p }
        }
        return best
    }

    // MARK: Trouble that happens once

    /// A job ended badly: a bang at its machine, and a hole in the wall unless it merely ran out of time.
    private func burst(_ w: CrowdWorld, _ e: Truth.Ended) {
        guard let k = machines.firstIndex(of: e.machine), k < w.staff.count, w.staff[k].door >= 0 else { return }
        if shown.count == 256 { shown.removeFirst(128) }
        shown.append(e.job); isAwake = true
        let at = w.spots[w.staff[k].door].at, m = w.truth.machines[k]
        w.note(.strike(at: at + SIMD3(0, 0, 0.4), force: e.kind == .timeout ? 2 : 6)); w.alarm(at: [at.x, at.y], fear: 40, noise: 60)
        guard e.kind != .timeout else { return }
        w.life.blast(w, at: at, radius: 3, strength: 2)
        let eye = at + SIMD3(0, 0, 0.7), middle = (m.low + m.high) / 2
        guard let hit = w.solids.trace(from: eye, to: SIMD3(middle.x, middle.y, eye.z)), hit.instance != .max, hit.material.strength < .infinity else { return }
        w.life.cut(hit.instance, .sphere(center: hit.point - hit.normal * 0.2, radius: e.kind == .outOfMemory ? 0.9 : 0.6, char: true))
    }

    // MARK: Mending

    /// Every hole made while the measured sides are about is remembered.
    func wounded(_ instance: InstanceID, _ edit: Edit, _ step: UInt64) {
        guard isAwake else { return }
        let low, high: SIMD3<Float>
        switch edit { case let .sphere(c, r, _): (low, high) = (c - r, c + r); case let .box(a, b, _): (low, high) = (a, b); case .restore: wounds.removeAll { $0.instance == instance }; return }
        if let k = wounds.firstIndex(where: { $0.instance == instance }) { wounds[k].low = simd_min(low, wounds[k].low); wounds[k].high = simd_max(high, wounds[k].high); wounds[k].last = step }
        else { wounds.append(Wound(instance: instance, low: low, high: high, last: step)) }
    }

    /// One building a second, when nobody has touched it for a while and nobody stands in the gap.
    private func mend(_ w: CrowdWorld) {
        guard w.stepCount % 30 == 11, !wounds.isEmpty else { return }
        let c = w.store.columns, g = w.grid.view
        for k in wounds.indices where w.stepCount - wounds[k].last > Self.calm && !w.windows.isKept(wounds[k].instance, w.stepCount) {
            let a = wounds[k], low = SIMD2(a.low.x, a.low.y) - 0.3, high = SIMD2(a.high.x, a.high.y) + 0.3, middle = (low + high) / 2; var blocked = false
            if w.stepCount - a.last < Self.patience {
                g.near(middle, (high - low).max() / 2) { j in
                    let p = c.place[j]; blocked = all(p .>= low) && all(p .<= high) && c.height[j] < a.high.z && c.height[j] > a.low.z - 1; return !blocked } }
            if blocked { continue }
            // Forgotten when it is done, should something come in between.
            w.life.cut(a.instance, .restore(fraction: 1)); wounds[k].last = w.stepCount; return
        }
    }
    var openWounds: Int { wounds.count }
}

extension CrowdWorld {
    /// One side as measured and as it stands. `shown` counts the fallen, who are getting up again; `coming` have not found room yet.
    public struct Muster: Sendable, Equatable { public var gigabytes = 0, perBody = 1, shown = 0, lying = 0, coming = 0 }
    public func muster() -> (zombies: Muster, soldiers: Muster) {
        var out = (zombies: Muster(perBody: sides.hordeScale), soldiers: Muster(perBody: sides.campScale)); let c = store.columns
        var have = Array(repeating: 0, count: sides.groups.count)
        for i in 0..<store.rows where c.flags[i].contains(.alive) { guard let g = sides.group(i, c.generation[i]) else { continue }
            have[g] += 1
            if sides.groups[g].isHorde { out.zombies.shown += 1; if c.posture[i] == .dead { out.zombies.lying += 1 } } else { out.soldiers.shown += 1; if c.posture[i] == .dead { out.soldiers.lying += 1 } } }
        for (k, g) in sides.groups.enumerated() {
            if g.isHorde { out.zombies.gigabytes += g.gigabytes; out.zombies.coming += g.want - have[k] } else { out.soldiers.gigabytes += g.gigabytes; out.soldiers.coming += g.want - have[k] } }
        return out
    }
    /// Whose gigabyte a row is.
    func claim(_ i: Int) -> Claim? { sides.group(i, store.columns.generation[i]).map { claims()[$0] } }
    /// By group.
    func claims() -> [Claim] { sides.groups.map { g in
        Claim(job: g.job, machine: g.isHorde ? Int(g.machine) : nil, gigabytes: g.gigabytes, perBody: g.isHorde ? sides.hordeScale : sides.campScale, mine: g.mine) } }
}

/// What a zombie or a soldier stands for. `machine` is a place in `Truth.machines`, nil for those who wait.
public struct Claim: Sendable, Equatable { public var job: UInt64, machine: Int?, gigabytes, perBody: Int, mine: Bool }

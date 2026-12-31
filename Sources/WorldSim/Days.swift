import simd
import VoxelEngine

// Where the city's own people spend their day: a share of them at work and out of sight, the others on resting places all over
// town and on the way between them.

/// A place people go: a machine's door, or ground to stand about on. `cells` are the nodes in plain sight of its middle.
struct Spot {
    var goal: GoalID, at: SIMD3<Float>
    /// How frightening it is there now and how many people are about.
    var fear: Float = 0, crowd: Float = 0
    var cells: Int32 = 0, area: Float = 0
    /// How many may be there or on their way, and how many are.
    var room: Int32 = 0, taken: Int32 = 0
    /// The machine whose door it is, or -1.
    var home: Int32 = -1
}

/// What `Columns.seat` says besides a number at a resting place.
enum Seat { static let none = UInt16.max, homeward = UInt16.max - 1, atDoor = UInt16.max - 2, last = UInt16.max - 6 }

extension Frame {
    static let knot = 5, mostCells = 1600

    /// Where number `slot` of place `k` stands. Five numbers make a knot; the knots lie as evenly over the place as its shape allows.
    @inline(__always) func seat(_ i: Int, _ k: Int, _ slot: UInt16) -> SIMD2<Float> {
        let knot = UInt32(slot) / UInt32(Self.knot), at = Int((UInt64(knot &* 2_654_435_769) &* UInt64(spots[k].cells)) >> 32)
        let n = Int(cells[k * Self.mostCells + at]), r = keyed.bits(i, c.generation[i], 0, .post), a = Keyed.unit(r) * 2 * .pi
        return ground.center(cellOfNode[n]) + SIMD2(sin(a), cos(a)) * (0.25 + 0.35 * Keyed.unit(r << 20))
    }

    /// Open ground all along the straight line? Follows the floor over steps.
    func open(_ p: SIMD2<Float>, _ z: Float, to q: SIMD2<Float>, clear: Int16 = 64) -> Bool {
        let d = q - p, steps = max(1, Int(simd_length(d) * 2.5)); var h = z
        for s in 1...steps {
            let n = ground.node(ground.cellOf(p + d * (Float(s) / Float(steps))), h)
            guard n >= 0, ground.clear[n] > clear || s == steps else { return false }
            h = Float(ground.z[n])
        }
        return true
    }
}

extension CrowdWorld {
    /// How many of a machine's people are out in the city and how many are in the building. `waiting` of those inside would go
    /// out if there were room for them. `roof` of those outside are on top of the building.
    public struct Residency: Sendable, Equatable { public var residents = 0, outside = 0, inside = 0, waiting = 0, roof = 0 }
    public func residency() -> [Residency] {
        let c = store.columns; var out = Array(repeating: Residency(), count: truth.machines.count)
        for i in 0..<store.rows where c.flags[i].contains(.alive) && Int(c.home[i]) < out.count {
            let k = Int(c.home[i]); out[k].residents += 1
            if c.posture[i] == .working { out[k].inside += 1 } else { out[k].outside += 1; if RoofView.isUp(c.goal[i]) { out[k].roof += 1 } }
        }
        for k in out.indices { out[k].waiting = max(0, out[k].inside - min(truth.machines[k].atWork, truth.machines[k].residents)) }
        return out
    }

    /// The fullest 8 x 8 units and what the people in them are about. For checks.
    func fullest(_ most: Int) -> [String] {
        struct Cell { var all = 0, resting = 0, stuck = 0, homeward = 0, ground: Float = 0, low = Float.infinity, high = -Float.infinity, goals: [Int: Int] = [:] }
        let c = store.columns, f = footing.view; var cells: [SIMD2<Int32>: Cell] = [:]
        for n in 0..<f.base where f.z[n] > -.infinity && !f.high[n] { cells[simd_int((f.center(n) / 8).rounded(.down)), default: Cell()].ground += 0.25 }
        for i in 0..<store.rows where c.flags[i].contains(.alive) && c.posture[i] != .working {
            let k = simd_int((c.place[i] / 8).rounded(.down)); var e = cells[k, default: Cell()]
            e.all += 1; e.low = min(e.low, c.height[i]); e.high = max(e.high, c.height[i]); e.goals[Int(c.goal[i]), default: 0] += 1
            if c.flags[i].contains(.lingering) { e.resting += 1 } else if simd_length(c.velocity[i]) < 0.15 { e.stuck += 1 }
            if c.seat[i] == Seat.homeward { e.homeward += 1 }
            cells[k] = e
        }
        return cells.sorted { ($0.value.all, $0.key.x, $0.key.y) > ($1.value.all, $1.key.x, $1.key.y) }.prefix(most).map { k, e in
            let goals = e.goals.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(4).map { g, n in
                g < spotCount ? "\(spots[g].home >= 0 ? "door" : "place") \(g) at \(Int(spots[g].at.x)),\(Int(spots[g].at.y)) (\(spots[g].taken)/\(spots[g].room)): \(n)" : "none: \(n)" }
            return "\(k.x * 8),\(k.y * 8) z \(e.low)...\(e.high): \(e.all) on \(Int(e.ground)) units, resting \(e.resting), stuck \(e.stuck), homeward \(e.homeward); \(goals.joined(separator: "; "))"
        }
    }

    // MARK: Who lives here

    /// One person per gigabyte: each machine's people appear, or leave, as its memory says.
    func house(_ machines: [Truth.Machine]) {
        guard !machines.isEmpty || settled else { return }
        while !open(machines, work: .max) {}
        while staff.count < min(machines.count, Self.homes) { staff.append(Staff()) }
        if groundMoved { keepPlaces(machines); roofs.survey(self, machines); comeIn() }
        groundMoved = false
        for k in staff.indices {
            if k < machines.count { house(k, machines[k].residents, atWork: machines[k].atWork) } else if staff[k].residents > 0 { house(k, 0, atWork: 0) }      // A machine that is gone takes its people along.
        }
    }
    private func house(_ k: Int, _ residents: Int, atWork: Int) {
        let c = store.columns
        if staff[k].residents > residents {
            for i in stride(from: store.rows - 1, through: 0, by: -1) where staff[k].residents > residents && c.home[i] == UInt16(k) && c.flags[i].contains(.alive) { remove(store.id(i)); staff[k].residents -= 1 }
        }
        staff[k].atWork = min(atWork, residents)
        let new = residents - staff[k].residents; guard new > 0 else { return }
        for _ in 0..<new {
            guard let id = dress(store.spawn(.civilian, at: .zero, height: Self.nowhere)) else { break }
            c.home[Int(id.index)] = UInt16(k); goIn(Int(id.index)); staff[k].residents += 1
        }
        scatter(k)
    }

    /// What is left to do before the first people can be seen: the machines it began with, and how far it has come.
    struct Opening { enum Stage { case places, ways, lengths, roofs, people }; var machines: [Truth.Machine], stage = Stage.places, next = 0 }
    /// Let the city's people move in, one small piece a call; true when they have. No step passes meanwhile, so the outcome is the
    /// same however the pieces are spread over time. `work`: cells a piece may visit. The first step does what is left.
    func open(_ machines: [Truth.Machine], work: Int) -> Bool {
        guard !settled, !machines.isEmpty else { return true }
        if moving == nil { moving = Opening(machines: Array(machines.prefix(Self.homes))) }
        let list = moving!.machines, k = moving!.next; var done = false
        switch moving!.stage {
        case .places:
            while staff.count < list.count { staff.append(Staff()) }
            // What changes from here on is a change to a city that has its places.
            groundMoved = false; layOut(list); done = true
        case .ways: paths.refresh(solids, work: work); done = paths.lastWork < work
        case .lengths: for b in k..<min(spotCount, k + 8) { measure(b) }; done = k + 8 >= spotCount
        case .roofs: done = roofs.survey(self, list, most: 8)
        case .people: if k < list.count { house(k, list[k].residents, atWork: list[k].atWork) }; done = k + 1 >= list.count
        }
        moving!.next = done ? 0 : k + (moving!.stage == .lengths ? 8 : 1)
        guard done else { return false }
        switch moving!.stage {
        case .places: moving!.stage = .ways
        case .ways: moving!.stage = .lengths
        case .lengths: moving!.stage = .roofs
        case .roofs: moving!.stage = .people
        case .people: moving = nil; settled = true
        }
        return settled
    }

    /// Into the building: still somebody, but out of sight and out of everyone's way.
    func goIn(_ i: Int) {
        let c = store.columns, door = staff[Int(c.home[i])].door
        c.posture[i] = .working; c.flags[i] = [.alive, .limp]; c.velocity[i] = .zero; c.lift[i] = 0; c.push[i] = .zero; c.wish[i] = .zero
        c.fear[i] = 0; c.timer[i] = 0; c.goal[i] = Store.none; c.seat[i] = Seat.none; c.height[i] = Self.nowhere
        if door >= 0 { c.place[i] = SIMD2(spots[door].at.x, spots[door].at.y) }
    }
    /// Beside a car that happens to be there just now, not into it.
    func stepOut(_ i: Int, at p: SIMD2<Float>, _ z: Float) {
        let c = store.columns, p = movers.view.out(p, z, traits[Int(c.kind[i].rawValue)].radius, footing.view) ?? p
        c.posture[i] = .standing; c.flags[i] = .alive; c.place[i] = p; c.height[i] = z; c.velocity[i] = .zero; c.timer[i] = 0
    }

    /// Everyone of machine `k` who is in the building without having to be goes where the day would have them by now: half are
    /// at a resting place, half on their way to one. Nobody starts at a door.
    func scatter(_ k: Int) {
        let c = store.columns, door = staff[k].door; guard door >= 0 else { return }
        count()
        let f = frame, v = footing.view
        var spare = staff[k].inside - staff[k].atWork
        for i in 0..<store.rows where spare > 0 && c.home[i] == UInt16(k) && c.flags[i].contains(.alive) && c.posture[i] == .working && !f.isOwn(i) {
            let r = keyed.bits(i, c.generation[i], stepCount, .place), lead = f.leader(i)
            // Companions stand with whoever leads them.
            if lead != i, c.posture[lead] != .working, Int(c.goal[lead]) < spotCount, c.seat[lead] < Seat.last {
                let a = Keyed.unit(r) * 2 * .pi, p = c.place[lead] + SIMD2(sin(a), cos(a)) * 0.42, z = c.height[lead]
                let n = v.node(v.cellOf(p), z)
                if n >= 0, v.clearance(p, Float(v.z[n])).d >= Frame.room {
                    stepOut(i, at: p, Float(v.z[n])); c.goal[i] = c.goal[lead]; c.seat[i] = c.seat[lead]
                    if c.flags[lead].contains(.lingering) { c.flags[i].insert(.lingering); c.timer[i] = c.timer[lead] }
                    spots[Int(c.goal[i])].taken += 1; spare -= 1; continue
                }
            }
            if likesRoofs(i, r), goUp(i) { spare -= 1; continue }
            guard let goal = freest(from: door, r) else { if goUp(i) { spare -= 1; continue }; break }
            let slot = UInt16(keyed.bits(i, c.generation[i], stepCount, .errand) % UInt64(spots[goal].room))
            var there = r >> 63 == 0
            if !there {
                // Set out from a place not far off and walk a part of the way in the mind.
                var from = goal, near = Self.noWay, draw = r
                for _ in 0..<12 where near > 90 { draw = Keyed.mix(draw); let j = drawn(draw); if j != goal, spots[j].cells > 0, travel[j * Self.spotLimit + goal] < near { near = travel[j * Self.spotLimit + goal]; from = j } }
                var (p, n) = middle(of: from, Keyed.mix(draw)), z = Float(v.z[n])
                let end = f.seat(i, goal, slot)
                for _ in 0..<Int((r >> 8) % 240) {
                    if simd_distance_squared(p, end) < 36 { there = true; break }
                    guard let h = f.way(p, z, spots[goal].goal) else { break }
                    if h == .zero { there = true; break }
                    let q = p + h * 0.5; n = v.node(v.cellOf(q), z); if n < 0 || v.clearance(q, Float(v.z[n])).d < Frame.room { break }
                    p = q; z = Float(v.z[n])
                }
                if !there { stepOut(i, at: p, z); c.posture[i] = .walking }
            }
            if there {      // Already at the resting place, on its own seat.
                var p = f.seat(i, goal, slot), n = v.node(v.cellOf(p), spots[goal].at.z)
                if n < 0 || v.clearance(p, Float(v.z[n])).d < Frame.room { (p, n) = middle(of: goal, r) }
                stepOut(i, at: p, Float(v.z[n])); c.flags[i].insert(.lingering); c.timer[i] = UInt16(1 + (r >> 8) % 700)
            }
            c.goal[i] = UInt16(goal); c.seat[i] = slot; spots[goal].taken += 1; spare -= 1
        }
    }

    /// The middle of one of a place's cells.
    private func middle(of k: Int, _ r: UInt64) -> (SIMD2<Float>, Int) {
        let n = Int(cells[k * Frame.mostCells + Int(r % UInt64(spots[k].cells))]); return (footing.view.center(footing.cell(of: n)), n)
    }

    /// One of the resting places, never a door. Few draws that all fall across the water send people over it for nothing, so
    /// everyone who draws does so a dozen times.
    @inline(__always) private func drawn(_ r: UInt64) -> Int { firstPlace + Int(r % UInt64(max(1, spotCount - firstPlace))) }

    /// Of a dozen places drawn that can be reached from `door`, one that is empty and not far; or any with room. People have a
    /// neighbourhood: without one, half the town would be crossing it at any time.
    private func freest(from door: Int, _ r: UInt64) -> Int? {
        let row = travel + door * Self.spotLimit; var best = -1, fill = Float.infinity
        func look(_ j: Int) {
            let s = spots[j]; guard s.taken < s.room, row[j] < Self.noWay else { return }
            let v = Float(s.taken) / Float(s.room) + row[j] / 150; if v < fill { fill = v; best = j }
        }
        var draw = r; for _ in 0..<12 where firstPlace < spotCount { draw = Keyed.mix(draw); look(drawn(draw)) }
        if best < 0 { for j in 0..<spotCount { look(j) } }
        return best >= 0 ? best : nil
    }

    func isOnRoof(_ i: Int) -> Bool { let c = store.columns, v = footing.view, n = v.node(v.cellOf(c.place[i]), c.height[i]); return n >= 0 && v.high[n] }
    /// The roofs changed: whoever has no floor or no place there any more is in the building again.
    private func comeIn() {
        let c = store.columns
        for i in 0..<store.rows where RoofView.isUp(c.goal[i]) && c.home[i] != Store.none && c.flags[i].contains(.alive) && c.flags[i].isDisjoint(with: [.limp, .airborne]) {
            if c.seat[i] != Seat.none && roofs.view.place(UInt16(RoofView.roof(c.goal[i])), c.seat[i]) == nil || !isOnRoof(i) { goIn(i) }
        }
    }

    // MARK: Every step

    /// Count who is where: people at or bound for each place, and in each building. Collects those who ask for something to do.
    @discardableResult private func count() -> Int {
        let c = store.columns; var asked = 0
        for s in 0..<spotCount { spots[s].taken = 0 }
        roofs.clear()
        for k in staff.indices { staff[k].inside = 0; staff[k].coming = 0; staff[k].next = -1; staff[k].first = -1 }
        staff.withUnsafeMutableBufferPointer { staff in
            for i in 0..<store.rows where (c.home[i] != Store.none || RoofView.isUp(c.goal[i])) && c.flags[i].contains(.alive) && !folk.isOwn(i, c) {
                if RoofView.isUp(c.goal[i]) { let r = RoofView.roof(c.goal[i])
                    if c.posture[i] != .dead, c.posture[i] != .climbing { if traits[Int(c.kind[i].rawValue)].infected { roofs.view.horde[r] += 1 } else { roofs.view.prey[r] += 1 } }
                    if roofs.view.place(UInt16(r), c.seat[i]) != nil { roofs.take(r, Int(c.seat[i])); continue }
                    if c.home[i] == Store.none { continue } }
                let k = Int(c.home[i])
                if c.posture[i] == .working {
                    staff[k].inside += 1
                    if staff[k].first < 0 { staff[k].first = i }; if staff[k].next < 0, i > staff[k].turn { staff[k].next = i }
                    continue
                }
                let g = Int(c.goal[i]), seat = c.seat[i]
                if seat == Seat.atShelter { asking[asked] = Int32(i); asked += 1; continue }
                if seat == Seat.homeward { staff[k].coming += 1 }
                if g < spotCount { if seat <= Seat.last { spots[g].taken += 1 } }
                else if c.kind[i] == .civilian, c.infection[i] == 0, c.posture[i] == .standing || c.posture[i] == .walking,
                        c.flags[i].isDisjoint(with: [.lingering, .limp, .ordered, .airborne, .stray, .holding]) { asking[asked] = Int32(i); asked += 1 }
            }
        }
        return asked
    }

    /// Send everyone who asks somewhere, in order of rows. A place is taken before one sets off, so nobody walks to a full one.
    func assign() {
        guard !staff.isEmpty, spotCount > 0 else { return }
        let c = store.columns, asked = count(), f = frame
        for a in 0..<asked {
            let i = Int(asking[a]), k = Int(c.home[i])
            if c.seat[i] == Seat.atShelter {      // Up, if nobody was faster.
                let h = Int(spots[Int(c.goal[i])].home); if h >= 0, goUp(i, h) { continue }
                c.goal[i] = f.refuges[a & 3]; c.seat[i] = Seat.none; continue
            }
            if RoofView.isUp(c.goal[i]), RoofView.roof(c.goal[i]) != k { goDown(i, RoofView.roof(c.goal[i])); continue }
            if RoofView.isUp(c.goal[i]) || isOnRoof(i) { leaveRoof(i, k); continue }
            guard c.goal[i] == Store.none else { continue }      // Already sent along with a companion.
            let wasAtDoor = c.seat[i] == Seat.atDoor
            if wasAtDoor {
                c.seat[i] = Seat.none
                // With the horde in the street whoever is at their door goes in, and so does whoever comes there afraid. They stay until it has passed.
                if isDreaded(k) || c.fear[i] > 40 { goIn(i); staff[k].inside += 1; continue }
                // In for somebody who comes out, so that exactly as many are at work as the machine says.
                if staff[k].inside < staff[k].atWork { goIn(i); staff[k].inside += 1; continue }
                if staff[k].inside > 0, staff[k].atWork > 0, relieve(k) { goIn(i); staff[k].inside += 1; continue }
            }
            // Companions wait for whoever leads them, and go along.
            let lead = f.leader(i), g = Int(c.goal[lead])
            if lead != i, c.posture[lead] != .working, g < spotCount, c.seat[lead] <= Seat.last, spots[g].cells > 0, simd_distance(c.place[i], c.place[lead]) < 5 {
                c.goal[i] = c.goal[lead]; c.seat[i] = c.seat[lead]; spots[g].taken += 1
                if c.flags[lead].contains(.lingering) { c.flags[i].insert(.lingering); c.timer[i] = c.timer[lead] &+ 2 }
                continue
            }
            let r = keyed.bits(i, c.generation[i], stepCount, .errand), door = staff[k].door
            if wasAtDoor, likesRoofs(i, r), goUp(i) { continue }
            if door >= 0, staff[k].inside + staff[k].coming < staff[k].atWork || r >> 56 < 28, f.way(c.place[i], c.height[i], spots[door].goal) != nil {
                c.goal[i] = UInt16(door); c.seat[i] = Seat.homeward; staff[k].coming += 1; continue
            }
            choose(i, r)
        }
        // Whoever is needed at work is called down from the roof first; not those of them who have turned, or hang on its wall.
        for k in staff.indices where staff[k].inside < staff[k].atWork && roofs.view.count[k] > 0 {
            for i in 0..<store.rows where staff[k].inside < staff[k].atWork && c.home[i] == UInt16(k) && c.goal[i] == RoofView.goal(k) && c.flags[i].contains(.alive) && c.flags[i].isDisjoint(with: [.limp, .airborne]) && !traits[Int(c.kind[i].rawValue)].infected && isOnRoof(i) { goIn(i); staff[k].inside += 1 }
        }
        // Fewer inside than at work: the measured number comes first, so people set off for the building at once, the near ones first.
        for k in staff.indices where staff[k].door >= 0 && staff[k].inside + staff[k].coming < staff[k].atWork {
            let door = SIMD2(spots[staff[k].door].at.x, spots[staff[k].door].at.y)
            for reach: Float in [30, 80, .infinity] {
                for i in 0..<store.rows where staff[k].inside + staff[k].coming < staff[k].atWork && c.home[i] == UInt16(k) && c.flags[i].contains(.alive) && c.kind[i] == .civilian && c.infection[i] == 0 {
                    guard c.seat[i] != Seat.homeward, c.posture[i] != .working, c.posture[i] != .running, c.flags[i].isDisjoint(with: [.limp, .ordered, .airborne, .stray]), simd_distance(c.place[i], door) < reach, frame.way(c.place[i], c.height[i], spots[staff[k].door].goal) != nil else { continue }
                    c.goal[i] = UInt16(staff[k].door); c.seat[i] = Seat.homeward; c.flags[i].remove(.lingering); c.timer[i] = 0; staff[k].coming += 1
                }
            }
        }
        // More inside than at work: they leave one by one.
        for k in staff.indices where staff[k].inside > staff[k].atWork && (Int(stepCount) + k) % 6 == 0 && stepCount >= staff[k].again && !isDreaded(k) {
            // The city is full: look again in a second.
            if !relieve(k) { staff[k].again = stepCount + 30 }
        }
    }

    /// Somebody on their own roof has been there long enough: mostly another place up there, else down to work in turn, or out by
    /// the door. More than are at work go in only where people wait inside anyway.
    private func leaveRoof(_ i: Int, _ k: Int) {
        let c = store.columns, r = keyed.bits(i, c.generation[i], stepCount, .errand), isUp = RoofView.isUp(c.goal[i])
        if isUp, r >> 62 != 0, strollRoof(i, r) { return }
        if staff[k].inside < staff[k].atWork || staff[k].inside > 0 && staff[k].atWork > 0 && relieve(k) { goIn(i); staff[k].inside += 1; return }
        let at = c.place[i], z = c.height[i], goal = c.goal[i], seat = c.seat[i]; goDown(i, k)
        if c.posture[i] == .working { staff[k].inside += 1; return }
        if choose(i, r) { return }
        guard isUp, staff[k].inside <= staff[k].atWork else { goIn(i); staff[k].inside += 1; return }
        c.place[i] = at; c.height[i] = z; c.goal[i] = goal; c.seat[i] = seat; c.flags[i].insert(.lingering); c.timer[i] = UInt16(150 + (r >> 20) % 300)
    }
    private func isDreaded(_ k: Int) -> Bool { staff[k].door >= 0 && dread.at(SIMD2(spots[staff[k].door].at.x, spots[staff[k].door].at.y), spots[staff[k].door].at.z).far < Dread.faint }

    /// One comes out of the building, in turn. False when there is nowhere to go.
    func relieve(_ k: Int) -> Bool {
        let i = staff[k].next >= 0 ? staff[k].next : staff[k].first; guard i >= 0, staff[k].door >= 0 else { return false }
        let at = spots[staff[k].door].at, v = footing.view, n = v.node(v.cellOf([at.x, at.y]), at.z); guard n >= 0 else { return false }
        stepOut(i, at: [at.x, at.y], Float(v.z[n]))
        let r = keyed.bits(i, store.columns.generation[i], stepCount, .errand)
        guard likesRoofs(i, r) && goUp(i) || choose(i, r) || goUp(i) else { goIn(i); return false }
        staff[k].turn = i; staff[k].next = -1; staff[k].first = -1; staff[k].inside -= 1
        return true
    }

    /// Somewhere with room that is not too far, for a person and the companions at hand.
    @discardableResult private func choose(_ i: Int, _ r: UInt64) -> Bool {
        let c = store.columns, f = frame, from = f.nearestSpot(i), row = travel + from * Self.spotLimit
        let home = travel + max(0, staff[Int(c.home[i])].door) * Self.spotLimit
        var best = -1, worth = Float.infinity, draw = r
        func look(_ j: Int, _ luck: Float) {
            let s = spots[j]; guard s.taken < s.room, row[j] < Self.noWay else { return }
            // Nobody goes for a stroll to where the horde is.
            let v = (row[j] + 0.7 * min(400, home[j]) + 25) * (0.5 + luck) * (1 + 2 * Float(s.taken) / Float(s.room)) * (f.dread.at(SIMD2(s.at.x, s.at.y), s.at.z).far < Dread.faint ? 20 : 1)
            // Only where there is a way from where they stand.
            if v < worth, f.way(c.place[i], c.height[i], s.goal) != nil { worth = v; best = j }
        }
        for _ in 0..<12 where firstPlace < spotCount { draw = Keyed.mix(draw); let j = drawn(draw); if j != from { look(j, Keyed.unit(draw >> 8)) } }
        if best < 0 { for j in 0..<spotCount { look(j, 0.5) } }
        guard best >= 0 else { return false }
        func send(_ j: Int, _ slot: UInt16) { c.goal[j] = UInt16(best); c.seat[j] = slot; c.timer[j] = 0; c.flags[j].remove(.lingering); spots[best].taken += 1 }
        let slot = UInt16((draw >> 20) % UInt64(spots[best].room)); send(i, slot)
        if i & 3 == 0 { for j in (i + 1)...(i + 3) where j < store.rows && f.leader(j) == i && c.posture[j] != .working && c.infection[j] == 0 {
            if c.flags[j].isDisjoint(with: [.limp, .ordered, .airborne, .stray]), c.posture[j] != .running, c.posture[j] != .down, !RoofView.isUp(c.goal[j]), simd_distance(c.place[i], c.place[j]) < 5 { send(j, slot) } } }
        return true
    }

    // MARK: The places

    /// Where a machine's people come out: the middle of one side when there is a street, or else the roomiest ground on or about
    /// its plot at its own height.
    private func entrance(_ k: Int, _ m: Truth.Machine) -> SIMD3<Float>? {
        let v = footing.view, mid = (m.low + m.high) / 2, out: Float = 1.2, side = Int(keyed.bits(k, 0, 0, .place) % 4)
        func ground(_ p: SIMD2<Float>) -> Int {
            guard p.x > v.low.x, p.y > v.low.y, p.x < v.low.x + Float(v.width) * Footing.cell, p.y < v.low.y + Float(v.depth) * Footing.cell else { return -1 }
            let cell = v.cellOf(p)
            for dz: Float in [0, 0.6, -0.6, 1.2, -1.2] { let n = v.node(cell, m.low.z + dz); if n >= 0, v.clear[n] >= 90, !v.high[n] { return n } }
            return -1
        }
        for turn in 0..<4 {
            let s = (side + turn) % 4, p = SIMD2(s == 0 ? m.low.x - out : (s == 1 ? m.high.x + out : mid.x), s == 2 ? m.low.y - out : (s == 3 ? m.high.y + out : mid.y)), n = ground(p)
            if n >= 0 { return [p.x, p.y, Float(v.z[n])] }
        }
        func probes(_ margin: Float, _ body: (SIMD2<Float>) -> Void) {
            let size = SIMD2(m.high.x - m.low.x, m.high.y - m.low.y) + 2 * margin, corner = SIMD2(m.low.x, m.low.y) - margin
            let nx = max(2, min(48, Int(size.x))), ny = max(2, min(48, Int(size.y)))
            for y in 0..<ny { for x in 0..<nx { body(corner + size * (SIMD2(Float(x), Float(y)) + 0.5) / SIMD2(Float(nx), Float(ny))) } }
        }
        func roomiest(_ margin: Float) -> SIMD3<Float>? {
            var best: SIMD3<Float>?, worth: Int16 = 0
            probes(margin) { p in let n = ground(p); if n >= 0, v.clear[n] > worth { worth = v.clear[n]; best = [p.x, p.y, Float(v.z[n])] } }
            return best
        }
        if let at = roomiest(3) { return at }
        // No known ground there: an island nobody has walked on yet. Look from above, so a closed room is never taken for one.
        var seeds: [SIMD3<Float>] = []
        probes(0) { p in let z = solids.support([p.x, p.y, m.high.z + 1]).z; if abs(z - m.low.z) < 1.5 { seeds.append([p.x, p.y, z]) } }
        extend(seeds)
        // Built in on all sides: the nearest street will do.
        for margin: Float in [3, 6, 12] { if let at = roomiest(margin) { return at } }
        return nil
    }

    func extend(_ seeds: [SIMD3<Float>], high: Bool = false) {
        guard let new = footing.extend(solids, from: seeds, high: high) else { return }
        survey(low: new.low, high: new.high)
    }

    /// People who can walk to each other, how many of them there are, and the ground found for them so far.
    private struct Quarter { var island: Int32, people = 0, area: Float = 0, full = false }

    /// The places of the city: a door for each machine, then resting places as far from each other as the ground allows, more of
    /// them where many people have little room.
    private func layOut(_ machines: [Truth.Machine]) {
        let v = footing.view; var quarters: [Quarter] = []
        func island(_ p: SIMD3<Float>) -> Int32 { paths.portals.island(paths.surface.stand(p, .person), .person) }
        // A door for each machine while there are enough. The rest share the nearest one they can walk to from their own ground.
        for k in staff.indices {
            guard let at = entrance(k, machines[k]) else { continue }
            if spotCount < Self.doorLimit { staff[k].door = spotCount; addSpot(at, reach: Self.walk); spots[spotCount - 1].home = Int32(k); continue }
            staff[k].door = (0..<spotCount).filter { paths.portals.connected(at, spots[$0].at, .person) }.min { simd_distance(spots[$0].at, at) < simd_distance(spots[$1].at, at) } ?? -1
        }
        let doorCount = spotCount; firstPlace = doorCount; guard doorCount > 0 else { return }
        for k in staff.indices {
            guard staff[k].door >= 0 else { continue }
            let i = island(spots[staff[k].door].at); guard i >= 0 else { continue }
            let q = quarters.firstIndex { $0.island == i } ?? { quarters.append(Quarter(island: i)); return quarters.count - 1 }()
            quarters[q].people += max(1, machines[k].residents - min(machines[k].atWork, machines[k].residents))
        }
        // One cell in nine is looked at.
        var ground: [(at: SIMD3<Float>, quarter: Int, open: Float, near: Float)] = []
        for y in stride(from: 1, to: v.depth, by: 3) { for x in stride(from: 1, to: v.width, by: 3) {
            let c = y * v.width + x; guard v.z[c] > -.infinity, v.clear[c] > 130, !v.high[c] else { continue }
            let p = v.center(c), at = SIMD3(p.x, p.y, Float(v.z[c])), i = island(at)
            if i >= 0, let q = quarters.firstIndex(where: { $0.island == i }) { ground.append((at, q, min(2.5, Float(v.clear[c]) / 256), 60)) }
        } }
        var owned = Array(repeating: false, count: footing.nodes), of: [Int] = []
        while spotCount < Self.spotLimit, let q = quarters.indices.filter({ !quarters[$0].full }).max(by: { Float(quarters[$0].people) / (quarters[$0].area + 1) < Float(quarters[$1].people) / (quarters[$1].area + 1) }) {
            var best = -1, worth: Float = 0
            for g in ground.indices where ground[g].quarter == q && ground[g].near > 7 { let w = ground[g].near * (0.6 + ground[g].open * 0.16); if w > worth { worth = w; best = g } }
            guard best >= 0 else { quarters[q].full = true; continue }
            let at = ground[best].at
            for g in ground.indices { ground[g].near = min(ground[g].near, simd_distance(ground[g].at, at)) }
            guard fill(spotCount, at, &owned) else { continue }
            addSpot(at, reach: Self.walk); of.append(q); quarters[q].area += spots[spotCount - 1].area
        }
        // As thinly as the ground allows, and never more than one to a unit.
        for s in doorCount..<spotCount {
            let q = quarters[of[s - doorCount]], density = min(1, max(0.3, 1.25 * Float(q.people) / max(1, q.area)))
            spots[s].room = Int32(min(Float(Seat.last), (spots[s].area * density).rounded(.up)))
        }
    }

    /// How far it is on foot between all places. As the crow flies, a place across the water would look near and everyone would be
    /// on the bridge.
    private func measure(_ b: Int) {
        for a in 0..<spotCount where a != b {
            travel[a * Self.spotLimit + b] = paths.distance(from: spots[a].at, goal: spots[b].goal, size: .person) ?? Self.noWay }
    }

    /// Gather the free cells in plain sight of `at` for place `k`. False when there is hardly any room.
    private func fill(_ k: Int, _ at: SIMD3<Float>, _ owned: inout [Bool]) -> Bool {
        let f = frame, v = footing.view, reach: Float = 18, middle = SIMD2(at.x, at.y), c0 = v.cellOf(middle - reach), c1 = v.cellOf(middle + reach)
        var found = 0, kept = 0
        for y in c0 / v.width...c1 / v.width { for x in c0 % v.width...c1 % v.width {
            let c = y * v.width + x, p = v.center(c); guard simd_distance_squared(p, middle) < reach * reach else { continue }
            let n = v.node(c, at.z); guard n >= 0, v.clear[n] >= 110, !owned[n], f.open(middle, at.z, to: p) else { continue }
            owned[n] = true; found += 1
            // More than fit are thinned out evenly.
            if kept < Frame.mostCells { cells[k * Frame.mostCells + kept] = Int32(n); kept += 1 }
            else { let r = Int(keyed.bits(found, UInt32(k), 0, .place) % UInt64(found)); if r < kept { cells[k * Frame.mostCells + r] = Int32(n) } }
        } }
        spots[k].cells = Int32(kept); spots[k].area = Float(found) * Footing.cell * Footing.cell
        return kept >= 24
    }

    /// The ground changed: places that lost theirs look for it again. An island rises and sinks, a wall falls on a door.
    private func keepPlaces(_ machines: [Truth.Machine]) {
        let v = footing.view, c = store.columns
        defer {     // Whoever stood still would not notice that the floor is gone.
            for i in 0..<store.rows where c.flags[i].contains(.alive) && c.posture[i] != .working && c.flags[i].isDisjoint(with: [.limp, .airborne, .stray]) {
                if traits[Int(c.kind[i].rawValue)].mass < 100, v.node(v.cellOf(c.place[i]), c.height[i]) < 0 { c.flags[i].insert(.stray); c.flags[i].remove(.lingering) }
            }
        }
        @inline(__always) func stands(_ at: SIMD3<Float>) -> Bool { let n = v.node(v.cellOf([at.x, at.y]), at.z); return n >= 0 && v.clear[n] >= 64 }
        for s in 0..<spotCount {
            let at = spots[s].at, k = Int(spots[s].home)
            if k >= 0 {
                if !stands(at), k < machines.count, let new = entrance(k, machines[k]) { spots[s].at = new; paths.move(spots[s].goal, to: [new]) }
                continue
            }
            var lost = 0
            for i in 0..<Int(spots[s].cells) where v.z[Int(cells[s * Frame.mostCells + i])] == -.infinity { lost += 1 }
            guard !stands(at) || lost * 10 > Int(spots[s].cells) || spots[s].room == 0 else { continue }      // No room: it was lost, and is there again.
            var new = at
            if !stands(at) {
                new.z = solids.support([at.x, at.y, at.z + 6]).z
                if !stands(new) { extend([new]) }
                guard stands(new) else { spots[s].room = 0; continue }
                spots[s].at = new; paths.move(spots[s].goal, to: [new])
            }
            var none = Array(repeating: false, count: footing.nodes)
            let density = spots[s].area > 0 ? min(1, Float(spots[s].room) / spots[s].area) : 0.5
            spots[s].room = fill(s, new, &none) ? Int32((spots[s].area * max(0.3, density)).rounded(.up)) : 0
        }
    }
}

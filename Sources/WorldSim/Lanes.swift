import Foundation
import simd

/// The streets as the app draws them, for the cars to drive on. Indices point into the arrays of this struct.
public struct StreetPlan: Sendable, Equatable {
    /// One direction of one street. `line` is where a car's middle runs, from stop bar to stop bar: it begins and ends clear of
    /// the junction, so a waiting car never blocks the cross street.
    public struct Lane: Sendable, Equatable {
        public var from, to: Int32, start, end: SIMD3<Float>, speed: Float
        /// The street's importance: where neither has waited too long, a boulevard goes before a side street.
        public var rank: UInt8
        public init(from: Int32, to: Int32, start: SIMD3<Float>, end: SIMD3<Float>, speed: Float = 7, rank: UInt8 = 0) {
            (self.from, self.to, self.start, self.end, self.speed, self.rank) = (from, to, start, end, speed, rank) }
        public var length: Float { simd_distance(start, end) }
    }
    /// A zebra over one or more lanes. A station past the end of a lane, or below zero, is one between the stop bar and the junction:
    /// a car then needs it clear for its whole turn.
    public struct Crossing: Sendable, Equatable {
        public var lanes: [Int32], stations: [Float], depth: Float
        public init(lanes: [Int32], stations: [Float], depth: Float = 0.9) { (self.lanes, self.stations, self.depth) = (lanes, stations, depth) }
    }
    /// A stall or a place at the kerb, reached from a lane at `station`.
    public struct Bay: Sendable, Equatable {
        public var lane: Int32, station: Float, place: SIMD3<Float>, yaw: Float, length: Float
        public init(lane: Int32, station: Float, place: SIMD3<Float>, yaw: Float, length: Float) {
            (self.lane, self.station, self.place, self.yaw, self.length) = (lane, station, place, yaw, length) }
    }
    public var junctions: Int, lanes: [Lane], crossings: [Crossing], bays: [Bay]
    public init(junctions: Int, lanes: [Lane], crossings: [Crossing] = [], bays: [Bay] = []) {
        (self.junctions, self.lanes, self.crossings, self.bays) = (junctions, lanes, crossings, bays) }
}

/// Traffic: who drives where, who goes first, who waits.
///
/// Cars follow one another along a lane, stop at the bar, and claim the whole turn through a junction before the nose enters it.
/// A claim needs room for the car on the far side, so a junction is never blocked. Turns that touch exclude each other. Order of
/// claims: emergency, longest wait beyond `patience`, rank of the street, longest wait, row. Nobody waits for ever.
public final class Lanes {
    public struct Car: Sendable, Equatable {
        public enum Place: UInt8, Sendable { case none, lane, turn, bay }
        public var place = Place.none, emergency = false
        /// Lane driven on, or left behind while turning; the lane after it; the bay stood in.
        public var lane: Int32 = -1, next: Int32 = -1, bay: Int32 = -1
        /// Middle of the car along the lane; while turning, how far it has come since its nose crossed the bar.
        public var station: Float = 0, speed: Float = 0, length: Float = 2.1, width: Float = 0.9
        /// Where to: a bay, or the end of a lane that leaves the map.
        public var goalLane: Int32 = -1, goalBay: Int32 = -1
        public var waited: Int32 = 0, arrived = false
        /// The bay it is sliding into or out of, and how much of the way across it is.
        public var berth: Int32 = -1, side: Float = 0
    }
    static let gap: Float = 0.18, brake: Float = 9, push: Float = 5, patience: Int32 = 300
    /// People and cars take turns at a zebra: neither side keeps it for longer than this many steps while the other waits.
    static let share: Int32 = 120

    public let plan: StreetPlan
    public private(set) var cars: [Car] = []
    private var free: [Int32] = [], order: [[Int32]], room: [Float], shut: [Bool]
    private let lengths: [Float], leaving: [[Int32]], arriving: [[Int32]]
    /// A turn is a pair of lanes that meet; those of a junction are numbered, and `conflicts` has a bit for each that touches it.
    private struct Turn { var from, to: Int32, junction: Int32, bit: Int32, length: Float, conflicts: UInt64 }
    private var turns: [Turn] = [], turnsFrom: [Range<Int>]
    private var held: [[Int32]], claims: [(junction: Int32, car: Int32)] = []
    /// Next lane for each lane and goal lane, 255-free: Int16, -1 where there is no way. One row for each goal in use.
    private var tables: [[Int16]], tableOf: [Int32]
    private struct Zebra { var people: Int32 = 0, waiting: Int32 = 0, clock: Int32 = 0, walk = false
        var car = false, close = false, urgent = false }
    private var zebras: [Zebra], zebrasOn: [[(station: Float, zebra: Int32)]]
    private var owner: [Int32]

    public init(plan: StreetPlan) {
        self.plan = plan
        let n = plan.lanes.count
        precondition(n < Int(Int16.max) && plan.lanes.allSatisfy { $0.from >= 0 && $0.to >= 0 && $0.from < plan.junctions && $0.to < plan.junctions })
        lengths = plan.lanes.map(\.length)
        var out = Array(repeating: [Int32](), count: plan.junctions), into = out
        for (i, l) in plan.lanes.enumerated() { out[Int(l.from)].append(Int32(i)); into[Int(l.to)].append(Int32(i)) }
        (leaving, arriving) = (out, into)
        order = Array(repeating: [], count: n); room = lengths; shut = Array(repeating: false, count: n)
        turnsFrom = Array(repeating: 0..<0, count: n); held = Array(repeating: [], count: plan.junctions)
        tables = []; tableOf = Array(repeating: -1, count: n)
        zebras = Array(repeating: Zebra(), count: plan.crossings.count); zebrasOn = Array(repeating: [], count: n)
        owner = Array(repeating: -1, count: plan.bays.count)
        for (z, c) in plan.crossings.enumerated() { for (l, s) in zip(c.lanes, c.stations) { zebrasOn[Int(l)].append((s, Int32(z))) } }
        for l in 0..<n { zebrasOn[l].sort { $0.station < $1.station } }
        for j in 0..<plan.junctions {
            let first = turns.count
            for a in into[j] {
                let start = turns.count
                // Back the way one came only at a dead end.
                let ahead = out[j].filter { plan.lanes[Int($0)].to != plan.lanes[Int(a)].from }
                for b in ahead.isEmpty ? out[j] : ahead {
                    let p = plan.lanes[Int(a)].end, q = plan.lanes[Int(b)].start
                    turns.append(Turn(from: a, to: b, junction: Int32(j), bit: Int32(turns.count - first), length: max(0.01, simd_distance(p, q)), conflicts: 0)) }
                turnsFrom[Int(a)] = start..<turns.count
            }
            precondition(turns.count - first <= 64, "junction \(j) has more than 64 turns")
            for a in first..<turns.count { for b in first..<turns.count where a != b && touch(turns[a], turns[b]) { turns[a].conflicts |= 1 << UInt64(turns[b].bit) } }
        }
    }

    // MARK: Cars

    /// A car in a bay, or at the start of a lane that comes from outside. Nil when the place is taken.
    public func add(length: Float, width: Float, bay: Int32) -> Int32? {
        guard owner[Int(bay)] < 0 else { return nil }
        let i = row(); cars[Int(i)].length = length; cars[Int(i)].width = width; cars[Int(i)].place = .bay; cars[Int(i)].bay = bay; cars[Int(i)].arrived = true; cars[Int(i)].berth = bay; cars[Int(i)].side = 1
        owner[Int(bay)] = i; return i
    }
    public func add(length: Float, width: Float, entering lane: Int32) -> Int32? {
        guard !shut[Int(lane)], fits(length, lane, at: length / 2) else { return nil }
        let i = row(); cars[Int(i)].length = length; cars[Int(i)].width = width
        put(i, on: lane, at: length / 2); return i
    }
    /// Take a car off the street: it left the map, or it is a wreck now and belongs to the bodies.
    public func remove(_ car: Int32) {
        let c = cars[Int(car)]; guard c.place != .none else { return }
        if c.place == .lane || c.place == .turn { leave(car, c.place == .turn ? c.next : c.lane) }
        drop(car)
        for b in owner.indices where owner[b] == car { owner[b] = -1 }
        cars[Int(car)] = Car(); free.append(car)
    }
    /// Reserve a bay and drive there. False when it is taken or there is no way; the car then keeps its old goal.
    public func park(_ car: Int32, in bay: Int32) -> Bool {
        guard owner[Int(bay)] < 0 || owner[Int(bay)] == car, let from = lane(of: car), reaches(from, car, plan.bays[Int(bay)].lane, bay) else { return false }
        release(car); owner[Int(bay)] = car
        cars[Int(car)].goalBay = bay; cars[Int(car)].goalLane = plan.bays[Int(bay)].lane; cars[Int(car)].arrived = false; return true
    }
    /// Drive to the end of a lane, usually one that leaves the map.
    public func send(_ car: Int32, to lane: Int32) -> Bool {
        guard let from = self.lane(of: car), from == lane || next(from, toward: lane) >= 0 else { return false }
        release(car); cars[Int(car)].goalBay = -1; cars[Int(car)].goalLane = lane; cars[Int(car)].arrived = false; return true
    }
    public func setEmergency(_ car: Int32, _ on: Bool) { cars[Int(car)].emergency = on }
    /// Is there a way for cars between two lanes, given what is shut?
    public func connected(_ from: Int32, _ to: Int32) -> Bool { from == to || next(from, toward: to) >= 0 }
    /// Shut a lane to new arrivals, or open it. Cars on it drive off.
    public func shut(_ lane: Int32, _ closed: Bool) {
        guard shut[Int(lane)] != closed else { return }
        shut[Int(lane)] = closed; for i in tableOf.indices { tableOf[i] = -1 }; used = 0 }

    public func pose(_ car: Int32) -> (place: SIMD3<Float>, direction: SIMD2<Float>)? {
        let c = cars[Int(car)]
        guard c.place != .none else { return nil }
        var (p, d) = c.place == .turn ? bend(c) : along(c.place == .bay ? plan.bays[Int(c.bay)].lane : c.lane, c.place == .bay ? plan.bays[Int(c.bay)].station : c.station)
        if c.side > 0 {
            let b = plan.bays[Int(c.berth)], t = c.side * c.side * (3 - 2 * c.side)
            p += (b.place - along(b.lane, b.station).0) * t; d = d * (1 - t) + SIMD2(cos(b.yaw), sin(b.yaw)) * t
        }
        return (p, simd_length_squared(d) > 1e-9 ? simd_normalize(d) : [1, 0])
    }
    private func along(_ lane: Int32, _ station: Float) -> (SIMD3<Float>, SIMD2<Float>) {
        let l = plan.lanes[Int(lane)], d = (l.end - l.start) / lengths[Int(lane)]; return (l.start + d * station, SIMD2(d.x, d.y)) }
    /// Out along one lane, round, and in along the other.
    private func bend(_ c: Car) -> (SIMD3<Float>, SIMD2<Float>) {
        let half = c.length / 2, whole = turns[turn(c.lane, c.next)!].length
        if c.station <= half { return along(c.lane, lengths[Int(c.lane)] - half + c.station) }
        if c.station >= half + whole { return along(c.next, c.station - half - whole) }
        let a = plan.lanes[Int(c.lane)], b = plan.lanes[Int(c.next)], u = simd_normalize(a.end - a.start), v = simd_normalize(b.end - b.start)
        let t = (c.station - half) / whole, k = simd_distance(a.end, b.start) * 0.4, m = 1 - t
        let p = a.end, q = a.end + u * k, r = b.start - v * k, s = b.start
        let d = (q - p) * (3 * m * m) + (r - q) * (6 * m * t) + (s - r) * (3 * t * t)
        return (p * (m * m * m) + q * (3 * m * m * t) + r * (3 * m * t * t) + s * (t * t * t), SIMD2(d.x, d.y))
    }

    // MARK: People

    /// How many stand at a zebra wanting to cross, and how many are on it now. Set before every step.
    public func people(at crossing: Int32, waiting: Int32, on: Int32) { zebras[Int(crossing)].waiting = waiting; zebras[Int(crossing)].people = on }
    public func mayWalk(_ crossing: Int32) -> Bool { zebras[Int(crossing)].walk }

    // MARK: Step

    public func step(_ dt: Float) {
        signals()
        grant()
        for l in order.indices { drive(Int32(l), dt) }
        turning(dt)
        for i in cars.indices where cars[i].place == .bay && cars[i].side < 1 { cars[i].side = min(1, cars[i].side + dt) }
    }

    /// A car that has its turn cannot stop for these: past the bar, or too soon after the junction.
    private func beyond(_ station: Float, _ z: Int32, _ lane: Int32) -> Bool { station - plan.crossings[Int(z)].depth / 2 >= lengths[Int(lane)] - 0.01 }
    private func soon(_ station: Float, _ z: Int32, _ length: Float) -> Bool { station - plan.crossings[Int(z)].depth / 2 < length + 1.5 }

    private func signals() {
        for i in cars.indices { let c = cars[i]
            guard c.place == .lane || c.place == .turn else { continue }
            let half = c.length / 2, here = c.place == .lane ? c.station : lengths[Int(c.lane)] - half + c.station
            see(c, c.lane, here, committed: c.next >= 0)
            if c.next >= 0 { see(c, c.next, here - lengths[Int(c.lane)] - turns[turn(c.lane, c.next)!].length, committed: true) }
        }
        for z in zebras.indices {
            var a = zebras[z]; a.clock += 1
            if a.walk {
                if a.urgent || a.waiting + a.people == 0 || (a.car && a.clock > Self.share) { a.walk = false; a.clock = 0 }
            } else if a.waiting > 0, !a.close, !a.urgent, !a.car || a.clock > Self.share { a.walk = true; a.clock = 0 }
            a.car = false; a.close = false; a.urgent = false; zebras[z] = a
        }
    }

    /// Tell the zebras of a lane about a car on it, or bound for it.
    private func see(_ c: Car, _ lane: Int32, _ middle: Float, committed: Bool) {
        for (s, z) in zebrasOn[Int(lane)] {
            let edge = s - plan.crossings[Int(z)].depth / 2, far = edge - middle - c.length / 2
            guard middle - c.length / 2 < s + plan.crossings[Int(z)].depth / 2, far < 12 else { continue }
            zebras[Int(z)].car = true; if c.emergency { zebras[Int(z)].urgent = true }
            let bound = committed && (lane == c.lane ? beyond(s, z, lane) : soon(s, z, c.length))
            if bound || far < -0.02 || (c.speed > 0.1 && far < c.speed * c.speed / (2 * Self.brake) + 0.3) { zebras[Int(z)].close = true }
        }
    }

    /// People on a zebra the turn would lead over? Then ask them to let the car by when their share is up.
    private func crowded(_ c: Car, _ to: Int32) -> Bool {
        var full = false
        for (s, z) in zebrasOn[Int(c.lane)] where beyond(s, z, c.lane) { if zebras[Int(z)].walk || zebras[Int(z)].people > 0 { full = true; zebras[Int(z)].car = true } }
        for (s, z) in zebrasOn[Int(to)] where soon(s, z, c.length) { if zebras[Int(z)].walk || zebras[Int(z)].people > 0 { full = true; zebras[Int(z)].car = true; if c.emergency { zebras[Int(z)].urgent = true } } }
        return full
    }

    /// Hand out turns through the junctions.
    private func grant() {
        claims.removeAll(keepingCapacity: true)
        for l in order.indices { guard let i = order[l].first(where: { cars[Int($0)].place == .lane }) else { continue }
            let c = cars[Int(i)], left = lengths[l] - c.length / 2 - c.station
            guard c.next < 0, !(c.goalLane == Int32(l)), c.goalLane >= 0 else { if c.next < 0 { cars[Int(i)].waited = 0 }; continue }
            // Ask in time to roll through, not from the far end of the street.
            guard left < c.speed * c.speed / (2 * Self.brake) + 1 else { continue }
            cars[Int(i)].waited += 1; claims.append((plan.lanes[l].to, i))
        }
        claims.sort { a, b in
            if a.junction != b.junction { return a.junction < b.junction }
            let u = cars[Int(a.car)], v = cars[Int(b.car)]
            if u.emergency != v.emergency { return u.emergency }
            let late = (u.waited > Self.patience, v.waited > Self.patience)
            if late.0 != late.1 { return late.0 }
            let ranks = (plan.lanes[Int(u.lane)].rank, plan.lanes[Int(v.lane)].rank)
            if !late.0, ranks.0 != ranks.1 { return ranks.0 > ranks.1 }
            return u.waited != v.waited ? u.waited > v.waited : a.car < b.car
        }
        var junction: Int32 = -1, kept: UInt64 = 0
        for claim in claims {
            if claim.junction != junction { junction = claim.junction; kept = 0 }
            let c = cars[Int(claim.car)], to = next(c.lane, toward: c.goalLane)
            guard to >= 0, let t = turn(c.lane, to) else { continue }
            var busy: UInt64 = 0
            for i in held[Int(junction)] { busy |= 1 << UInt64(turns[turn(cars[Int(i)].lane, cars[Int(i)].next)!].bit) }
            let mine = turns[t].conflicts | 1 << UInt64(turns[t].bit)
            if busy & mine == 0, kept & mine == 0, fits(c.length, to, at: c.length / 2), !crowded(c, to) {
                cars[Int(claim.car)].next = to; cars[Int(claim.car)].waited = 0
                held[Int(junction)].append(claim.car)
                room[Int(to)] -= c.length + Self.gap
            } else if c.emergency || c.waited > Self.patience {
                // Those behind in the order may not slip in ahead of one who is owed the way.
                kept |= mine
            }
        }
    }

    private func drive(_ l: Int32, _ dt: Float) {
        var lead = Float.infinity, slot = 0
        while slot < order[Int(l)].count {
            let i = order[Int(l)][slot]; var c = cars[Int(i)]
            guard c.place == .lane else { slot += 1; continue }
            c.side = max(0, c.side - dt)
            let length = lengths[Int(l)], half = c.length / 2
            // Where the nose must be able to stop: behind the car in front, the bar, the bay, or people.
            var stop = lead - Self.gap
            let bay = c.goalBay >= 0 && c.goalLane == l ? plan.bays[Int(c.goalBay)].station : -1
            if bay >= 0 { stop = min(stop, bay + half) } else if c.next < 0 { stop = min(stop, length) }
            for (s, z) in zebrasOn[Int(l)] where !beyond(s, z, l) {
                let edge = s - plan.crossings[Int(z)].depth / 2
                if zebras[Int(z)].walk || zebras[Int(z)].people > 0, c.station + half <= edge + 0.01 { stop = min(stop, edge) }
            }
            let left = stop - (c.station + half), top = plan.lanes[Int(l)].speed * (c.emergency ? 1.4 : 1)
            // The fastest that still stops in time, with this step's travel counted.
            let safe = left <= 0 ? 0 : max(0, (Self.brake * Self.brake * dt * dt + 2 * Self.brake * left).squareRoot() - Self.brake * dt)
            c.speed = min(c.speed + Self.push * dt, top, safe)
            c.station += min(c.speed * dt, max(0, left))
            if bay >= 0, abs(c.station - bay) < 0.05, c.side == 0 || c.berth == c.goalBay {
                c.place = .bay; c.bay = c.goalBay; c.berth = c.bay; c.goalBay = -1; c.goalLane = -1; c.lane = -1; c.speed = 0; c.arrived = true; c.waited = 0
                cars[Int(i)] = c; order[Int(l)].remove(at: slot); room[Int(l)] += c.length + Self.gap; continue
            }
            if c.goalLane == l, bay < 0, length - c.station - half < 0.05 { c.arrived = true }
            lead = c.station - half
            if c.next >= 0, c.station + half >= length - 0.001 {
                // The nose crosses the bar: from here on the car is the junction's, and counts on the next lane.
                order[Int(l)].remove(at: slot); room[Int(l)] += c.length + Self.gap
                c.place = .turn; c.station = 0; cars[Int(i)] = c; order[Int(c.next)].append(i); continue
            }
            cars[Int(i)] = c; slot += 1
        }
    }

    private func turning(_ dt: Float) {
        for j in held.indices { var k = 0
            while k < held[j].count {
                let i = held[j][k]; var c = cars[Int(i)]
                guard c.place == .turn else { k += 1; continue }
                let t = turns[turn(c.lane, c.next)!]
                c.side = max(0, c.side - dt)
                c.speed = min(c.speed + Self.push * dt, plan.lanes[Int(c.next)].speed * (c.emergency ? 0.8 : 0.6)); c.station += c.speed * dt
                // Done when the tail has left the junction.
                if c.station >= t.length + c.length {
                    c.place = .lane; c.lane = c.next; c.next = -1; c.station -= t.length + c.length / 2; held[j].remove(at: k)
                } else { k += 1 }
                cars[Int(i)] = c
            }
        }
    }

    // MARK: Insides

    private func row() -> Int32 { if let i = free.popLast() { return i }; cars.append(Car()); return Int32(cars.count - 1) }
    private func put(_ i: Int32, on lane: Int32, at station: Float) {
        cars[Int(i)].place = .lane; cars[Int(i)].lane = lane; cars[Int(i)].station = station
        order[Int(lane)].append(i); room[Int(lane)] -= cars[Int(i)].length + Self.gap }
    private func leave(_ i: Int32, _ lane: Int32) { if let k = order[Int(lane)].firstIndex(of: i) { order[Int(lane)].remove(at: k); room[Int(lane)] += cars[Int(i)].length + Self.gap } }
    /// Give back a turn not yet begun, or being driven.
    private func drop(_ i: Int32) {
        for j in held.indices { if let k = held[j].firstIndex(of: i) { held[j].remove(at: k)
            if cars[Int(i)].place == .lane { room[Int(cars[Int(i)].next)] += cars[Int(i)].length + Self.gap } } }
        cars[Int(i)].next = -1
    }
    /// Give up the bay it was heading for, and pull out of the one it stands in.
    private func release(_ i: Int32) {
        for b in owner.indices where owner[b] == i { owner[b] = -1 }
        if cars[Int(i)].place == .lane { drop(i) }
        if cars[Int(i)].place == .bay { let b = plan.bays[Int(cars[Int(i)].bay)]
            cars[Int(i)].bay = -1; cars[Int(i)].place = .lane; cars[Int(i)].lane = b.lane; cars[Int(i)].station = b.station; cars[Int(i)].speed = 0
            let k = order[Int(b.lane)].firstIndex { cars[Int($0)].place == .lane && cars[Int($0)].station < b.station } ?? order[Int(b.lane)].firstIndex { cars[Int($0)].place == .turn } ?? order[Int(b.lane)].count
            order[Int(b.lane)].insert(i, at: k); room[Int(b.lane)] -= cars[Int(i)].length + Self.gap }
    }
    /// The lane a car's next decision starts from; nil when it stands in a bay and the kerb is not clear.
    private func lane(of i: Int32) -> Int32? {
        let c = cars[Int(i)]
        switch c.place {
        case .none: return nil
        case .lane: return c.lane
        case .turn: return c.next
        case .bay: let b = plan.bays[Int(c.bay)]; return fits(c.length, b.lane, at: b.station) ? b.lane : nil
        }
    }
    /// Can it reach the bay, counting that one cannot back up along a lane?
    private func reaches(_ from: Int32, _ car: Int32, _ lane: Int32, _ bay: Int32) -> Bool {
        let c = cars[Int(car)], at = c.place == .bay ? plan.bays[Int(c.bay)].station : (c.place == .turn ? 0 : c.station)
        if from == lane { return plan.bays[Int(bay)].station >= at }
        return next(from, toward: lane) >= 0
    }
    private func fits(_ length: Float, _ lane: Int32, at station: Float) -> Bool {
        guard room[Int(lane)] >= length + Self.gap else { return false }
        for i in order[Int(lane)] { let c = cars[Int(i)]
            if abs((c.place == .turn ? c.length / 2 : c.station) - station) < (c.length + length) / 2 + Self.gap { return false } }
        return true
    }
    private func turn(_ from: Int32, _ to: Int32) -> Int? { turnsFrom[Int(from)].first { turns[$0].to == to } }

    private var used = 0
    private var reach: [Float] = [], work: [Int32] = []
    /// The lane to take after `from` on the shortest way to `goal`, or -1. A goal's table is worked out once and kept.
    private func next(_ from: Int32, toward goal: Int32) -> Int32 {
        if tableOf[Int(goal)] < 0 {
            let n = lengths.count
            if used == tables.count { tables.append(Array(repeating: -1, count: n)) }
            for i in 0..<n { tables[used][i] = -1 }
            if reach.count != n { reach = Array(repeating: .infinity, count: n) }
            for i in 0..<n { reach[i] = .infinity }
            reach[Int(goal)] = 0; work.removeAll(keepingCapacity: true); work.append(goal)
            var at = 0
            // Few lanes: a queue that may visit one again is simpler than a heap and as fast.
            while at < work.count { let b = work[at]; at += 1
                guard !shut[Int(b)] else { continue }
                for a in arriving[Int(plan.lanes[Int(b)].from)] { guard let t = turn(a, b) else { continue }
                    let sum = reach[Int(b)] + turns[t].length + lengths[Int(b)]
                    if sum < reach[Int(a)] - 1e-4 { reach[Int(a)] = sum; tables[used][Int(a)] = Int16(b); if a != goal { work.append(a) } } }
            }
            tableOf[Int(goal)] = Int32(used); used += 1
        }
        return Int32(tables[Int(tableOf[Int(goal)])][Int(from)])
    }

    /// Do two turns come within a car's width of each other?
    private func touch(_ a: Turn, _ b: Turn) -> Bool {
        if a.to == b.to || a.from == b.from { return true }
        let p = plan.lanes[Int(a.from)].end, q = plan.lanes[Int(a.to)].start, r = plan.lanes[Int(b.from)].end, s = plan.lanes[Int(b.to)].start
        for i in 0...8 { for j in 0...8 where simd_distance(p + (q - p) * (Float(i) / 8), r + (s - r) * (Float(j) / 8)) < 1.3 { return true } }
        return false
    }

    var bytes: Int { cars.capacity * MemoryLayout<Car>.stride + tables.count * lengths.count * 2 + turns.count * MemoryLayout<Turn>.stride + lengths.count * 64 }

    // MARK: For tests
    /// Pairs of cars inside one junction whose turns touch. Must be zero.
    var clashes: Int {
        var n = 0
        for list in held { for (k, i) in list.enumerated() { for j in list[(k + 1)...] {
            let a = turns[turn(cars[Int(i)].lane, cars[Int(i)].next)!], b = turns[turn(cars[Int(j)].lane, cars[Int(j)].next)!]
            if a.bit == b.bit || a.conflicts >> UInt64(b.bit) & 1 != 0 { n += 1 } } } }
        return n
    }
}

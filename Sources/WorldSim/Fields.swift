import Foundation
import Synchronization
import simd
import VoxelEngine

/// The way to a goal from everywhere at once. Bodies with one goal share one field and a lookup is a few array reads.
///
/// A field keeps four bits for each cell: the way to go. Distances follow from the ways, so they are worked out only where a
/// repair needs them. One field is worked on at a time, in scratch memory, and replaces the old one in a single step, so a reader
/// never sees half of one. While a field is unfinished the surface stands still; edits wait their turn, a few steps at most.
public final class Fields: Pathing {
    public let surface: Surface, portals: Portals
    static let slots = 1024
    static let far = Int32.max / 2

    private struct Slot {
        var alive = false, crowded = false, measured = false
        var points: [SIMD3<Float>] = []
        /// As far as the field goes, in the cost of a way.
        var reach = Fields.far
    }
    private struct Plane { var goals: [Int32] = [], asked: UInt64 = 0, crowd: UnsafeMutablePointer<UInt8>? }
    private enum Stage { case idle, orphans, border, settle }

    private var slots: [Slot] = [], planes: [Plane] = [], order: UInt64 = 1
    /// By plane: for each sheet the number of the block that holds its ways. Block 0 is empty and stands for every sheet the
    /// field does not reach, so a field costs memory only where it goes.
    private let table: UnsafeMutablePointer<UnsafeMutablePointer<Int32>?>
    private let blocks: UnsafeMutablePointer<UInt8>
    private var blockCount = 1, freeBlocks = Pile(), spareIndex: [UnsafeMutablePointer<Int32>] = []
    private static let mostBlocks = 1 << 21
    private struct Ways {
        let index: UnsafeMutablePointer<Int32>, blocks: UnsafeMutablePointer<UInt8>
        @inline(__always) subscript(_ n: Int) -> UInt8 { blocks[Int(index[n >> 8]) << 7 | (n & 255) >> 1] >> UInt8((n & 1) << 2) & 15 }
    }
    @inline(__always) private func waysOf(_ i: Int) -> Ways? { table[i].map { Ways(index: $0, blocks: blocks) } }
    private let lengths: UnsafeMutablePointer<UnsafeMutablePointer<UInt16>?>
    private let generations: UnsafeMutablePointer<UInt8>
    /// Set by any reader that finds no field for its size; the next refresh builds one.
    private let wanted: UnsafeMutablePointer<Atomic<UInt8>>
    /// A field whose repair has not run yet: "no way" is not to be believed.
    private let doubtful: UnsafeMutablePointer<UInt8>
    private var spareLengths: [UnsafeMutablePointer<UInt16>] = [], spareCrowds: [UnsafeMutablePointer<UInt8>] = []

    // Scratch for the one field being worked on.
    private let distance, before: UnsafeMutablePointer<Int32>, way: UnsafeMutablePointer<UInt8>, known: UnsafeMutablePointer<UInt32>
    /// Between one way and the next: the direction for each of the 64 pairs.
    private let leans: UnsafeMutablePointer<SIMD2<Float>>
    private let calm, crowdNow: UnsafeMutablePointer<UInt8>
    private var epoch: UInt32 = 0, visited = Pile(), trail = Pile(), recheck = Pile()
    private var stage = Stage.idle, plane = 0, cursor = 0, orphanCount = 0, whole = false
    private var ring = Ring(), seeds = Heap(), front: Int32 = 0
    private var repairs = Int.max, tookIn = false
    /// While the ground changes: how much more work went into first fields than into the change. Neither gets ahead by more than one piece.
    private var ahead = 0

    /// Cells visited by the last refresh.
    public private(set) var lastWork = 0
    public private(set) var fieldsBuilt = 0, fieldsRepaired = 0

    public init(surface: Surface) {
        self.surface = surface; portals = Portals(surface: surface)
        let n = surface.capacity * 256
        table = Surface.reserve(Self.slots * 3); blocks = Surface.reserve(Self.mostBlocks * 128); lengths = Surface.reserve(Self.slots * 3)
        generations = Surface.reserve(Self.slots); doubtful = Surface.reserve(Self.slots * 3)
        wanted = .allocate(capacity: Self.slots * 3)
        for i in 0..<Self.slots * 3 { (wanted + i).initialize(to: Atomic(0)) }
        leans = Surface.reserve(64)
        for d in 0..<8 { for e in 0..<8 { let u = Self.unit(d) + Self.unit(e); leans[d << 3 | e] = simd_length(u) > 0.1 ? simd_normalize(u) : Self.unit(d) } }
        distance = Surface.reserve(n); before = Surface.reserve(n); way = Surface.reserve(n); known = Surface.reserve(n); calm = Surface.reserve(n); crowdNow = Surface.reserve(n)
    }

    deinit {
        for i in 0..<Self.slots * 3 { table[i]?.deallocate(); lengths[i]?.deallocate() }
        for p in planes { p.crowd?.deallocate() }
        for p in spareIndex { p.deallocate() }; blocks.deallocate(); freeBlocks.free(); for p in spareLengths { p.deallocate() }; for p in spareCrowds { p.deallocate() }
        table.deallocate(); lengths.deallocate(); generations.deallocate(); doubtful.deallocate()
        wanted.deinitialize(count: Self.slots * 3); wanted.deallocate()
        leans.deallocate(); distance.deallocate(); before.deallocate(); way.deallocate(); known.deallocate(); calm.deallocate(); crowdNow.deallocate()
        visited.free(); trail.free(); recheck.free(); ring.free(); seeds.free()
    }

    // MARK: Goals

    /// Any of the points will do: a body goes to the one that is nearest on foot. A point inside a solid means the nearest place
    /// beside it, so name a building by its doors.
    public func goal(_ points: [SIMD3<Float>]) -> GoalID { goal(points, crowded: false, measured: false) }

    /// `crowded`: a busy street counts as a longer one. `measured`: `distance` answers from a table (two bytes a cell more).
    /// `reach`: nobody further than this on foot will ask; beyond it there is no way.
    public func goal(_ points: [SIMD3<Float>], crowded: Bool, measured: Bool, reach: Float = .infinity) -> GoalID {
        let s = slots.firstIndex { !$0.alive } ?? slots.count
        if s == slots.count {
            guard s < Self.slots else { preconditionFailure("more than \(Self.slots) goals alive") }
            slots.append(Slot()); for _ in 0..<3 { var p = Plane(); p.goals.reserveCapacity(32); planes.append(p) }
        }
        slots[s] = Slot(alive: true, crowded: crowded, measured: measured, points: points)
        if reach < 1e6 { slots[s].reach = Int32(reach / Surface.cell * Float(Way.straight)) }
        return GoalID(raw: UInt32(generations[s]) << 10 | UInt32(s))
    }

    /// The goal itself has moved. Until the new field is ready bodies follow the old one.
    public func move(_ goal: GoalID, to points: [SIMD3<Float>]) {
        guard let s = slot(goal) else { return }
        slots[s].points = points
        for c in 0..<3 where table[s * 3 + c] != nil {
            place(s * 3 + c, into: &trail)
            if !same(trail, planes[s * 3 + c].goals) { ask(s * 3 + c) }
        }
    }

    public func release(_ goal: GoalID) {
        guard let s = slot(goal) else { return }
        slots[s].alive = false; slots[s].points.removeAll()
        // 63 values: a handle stays below 65,535 and fits the body table's column.
        generations[s] = (generations[s] + 1) % 63
        for i in s * 3..<s * 3 + 3 {
            if stage != .idle, plane == i { stage = .idle; ring.clear(); seeds.count = 0 }
            if let p = table[i] { for s in 0..<surface.sheets where p[s] != 0 { drop(&p[s]) }; spareIndex.append(p); table[i] = nil }
            if let p = lengths[i] { spareLengths.append(p); lengths[i] = nil }
            if let p = planes[i].crowd { memset(p, 0, surface.nodes); spareCrowds.append(p); planes[i].crowd = nil }
            planes[i].goals.removeAll(keepingCapacity: true); planes[i].asked = 0; doubtful[i] = 0
            wanted[i].store(0, ordering: .relaxed)
        }
    }

    /// Have a field ready before the first body asks for it.
    public func prepare(_ goal: GoalID, _ size: SizeClass) { if let s = slot(goal) { want(s * 3 + Int(size.rawValue)) } }
    public func isReady(_ goal: GoalID, _ size: SizeClass) -> Bool {
        guard let s = slot(goal) else { return false }
        let i = s * 3 + Int(size.rawValue)
        return table[i] != nil && doubtful[i] == 0 && planes[i].asked == 0
    }
    /// Nothing to build, repair or take in as of the last refresh.
    public var isSettled: Bool {
        if stage != .idle || repairs < planes.count || surface.hasWaiting { return false }
        for i in planes.indices where planes[i].asked != 0 || wanted[i].load(ordering: .relaxed) != 0 { return false }
        return true
    }

    @inline(__always) private func slot(_ goal: GoalID) -> Int? {
        let s = Int(goal.raw & 1023)
        return s < slots.count && slots[s].alive && UInt32(generations[s]) == goal.raw >> 10 ? s : nil
    }
    private func ask(_ i: Int) { if planes[i].asked == 0 { planes[i].asked = order; order += 1 } }
    private func want(_ i: Int) { if table[i] == nil { wanted[i].store(1, ordering: .relaxed) } }

    /// Count heads, by one-unit bin, into the price of each cell and ask for the crowded fields anew. Call it every second or so.
    func weigh(_ grid: SpatialGrid) {
        let v = surface, low = SIMD2(v.low.x, v.low.y) - grid.origin
        for s in 0..<v.sheets {
            let (x0, y0) = v.column(s << 8)
            for y in 0..<16 {
                let by = Int((low.y + (Float(y0 + y) + 0.5) * Surface.cell).rounded(.down))
                for x in 0..<16 {
                    let bx = Int((low.x + (Float(x0 + x) + 0.5) * Surface.cell).rounded(.down)), n = s << 8 | y << 4 | x
                    guard bx >= 0, by >= 0, bx < grid.width, by < grid.depth else { crowdNow[n] = 0; continue }
                    let k = by * grid.width + bx, heads = Int(grid.starts[k + 1] - grid.starts[k])
                    crowdNow[n] = UInt8(min(40, heads * max(0, heads - 1)))
                }
            }
        }
        for i in planes.indices where slots[i / 3].crowded && table[i] != nil { ask(i) }
    }

    /// Bytes held: fields, scratch, portals and the surface.
    public var bytes: Int {
        let n = surface.nodes
        var b = surface.bytes + portals.bytes + n * (4 + 4 + 1 + 4 + 1 + 1) + Self.slots * 3 * 20
        for i in planes.indices {
            if table[i] != nil { b += surface.sheets * 4 }; if lengths[i] != nil { b += n * 2 }; if planes[i].crowd != nil { b += n } }
        return b + (blockCount - freeBlocks.count) * 128 + freeBlocks.bytes + spareIndex.count * surface.sheets * 4 + spareLengths.count * n * 2 + spareCrowds.count * n + visited.bytes + trail.bytes + recheck.bytes + ring.bytes + seeds.bytes
    }

    // MARK: Asking

    /// `nil`: there is no way. Zero: arrived, or the answer is not ready yet; stay.
    public func heading(from p: SIMD3<Float>, goal: GoalID, size: SizeClass) -> SIMD2<Float>? {
        let s = Int(goal.raw & 1023), i = s * 3 + Int(size.rawValue)
        guard UInt32(generations[s]) == goal.raw >> 10 else { return nil }
        guard let ways = waysOf(i) else {
            if wanted[i].load(ordering: .relaxed) == 0 { wanted[i].store(1, ordering: .relaxed) }
            return .zero
        }
        let own = surface.own(p, size), n = own >= 0 ? own : surface.stand(p, size)
        guard n >= 0 else { return nil }
        let w = ways[n]
        let c = Int(size.rawValue), d = Int(w) &- 1
        if UInt(bitPattern: d) > 7 { return w == Way.arrived || doubtful[i] != 0 ? .zero : nil }
        // With room on every side the exact place in the cell does not matter: keep it, and lean into the next turn.
        if c < 2, own >= 0, surface.fit[n] >> UInt8(6 + c) & 1 != 0 {
            let inside = (n &+ 1) & 14 != 0 && (n >> 4 &+ 1) & 14 != 0
            let m = inside ? n &+ Way.dx(d) &+ Way.dy(d) << 4 : surface.across(n, d, giant: false)
            if surface.fit[m] >> UInt8(6 + c) & 1 != 0 { let e = Int(ways[m]) &- 1; return leans[UInt(bitPattern: e) > 7 ? d &* 9 : d << 3 | e] }
        }
        guard surface.open[n * 3 + c] >> UInt8(d) & 1 != 0 else { return .zero }
        let m = surface.across(n, d, giant: c == 2)
        // Tight: hold to the line between the two standing places, which was tested for this body.
        let a = surface.spot(n, person: c == 0), q = SIMD2(p.x, p.y) - a
        var along = leans[d * 9], length: Float = d & 1 == 0 ? Surface.cell : Surface.cell * 1.41421356
        if c == 0, surface.anchor[n] | surface.anchor[m] != 0 {
            let ab = surface.spot(m, person: true) - a
            length = simd_length(ab); along = ab / length
        }
        let off = along * max(0, min(length, simd_dot(q, along))) - q, square = simd_length_squared(off)
        if square < 1e-8 { return along }
        let gap = square.squareRoot()
        if gap >= 0.06 { return off / gap }
        let v = along * (1 - gap / 0.06) + off / 0.06, l = simd_length(v)
        return l > 1e-4 ? v / l : along
    }

    /// The way a crowd flows: the steps down the field from the four cells about `p`, a few cells far, blended by nearness. Smooth
    /// from place to place and round corners, where `heading` holds to the eight ways and, in tight places, to a tested line.
    /// It may lean on a wall, so it is for bodies that slide along walls. Answers nil and zero as `heading` does.
    func flow(from p: SIMD3<Float>, goal: GoalID, size: SizeClass) -> SIMD2<Float>? {
        let s = Int(goal.raw & 1023), i = s * 3 + Int(size.rawValue), c = Int(size.rawValue)
        guard UInt32(generations[s]) == goal.raw >> 10 else { return nil }
        guard let ways = waysOf(i) else { return heading(from: p, goal: goal, size: size) }
        let own = surface.own(p, size), n = own >= 0 ? own : surface.stand(p, size)
        guard n >= 0 else { return nil }
        let w = ways[n]
        if w == Way.arrived { return .zero }
        if w == Way.none { return doubtful[i] != 0 ? .zero : nil }
        let steps = surface.steps(giant: c == 2), open = surface.open
        @inline(__always) func run(_ from: Int) -> SIMD2<Float> {
            var n = from, x = 0, y = 0
            for _ in 0..<4 {
                let d = Int(ways[n]) &- 1
                guard UInt(bitPattern: d) < 8, open[n * 3 + c] >> UInt8(d) & 1 != 0 else { break }
                x += Way.dx(d); y += Way.dy(d); n = steps.across(n, d)
            }
            return SIMD2(Float(x), Float(y))
        }
        var q = (SIMD2(p.x, p.y) - SIMD2(surface.low.x, surface.low.y)) * (1 / Surface.cell)
        q -= q.rounded(.down) + 0.5
        // The neighbours on the side `p` leans to: along x, along y, and between them.
        let dx = q.x >= 0 ? 0 : 4, dy = q.y >= 0 ? 2 : 6, across = dx == 0 ? (dy == 2 ? 1 : 7) : (dy == 2 ? 3 : 5)
        let u = abs(q.x), v = abs(q.y), mask = open[n * 3 + c]
        var sum = run(n) * ((1 - u) * (1 - v))
        if mask >> UInt8(dx) & 1 != 0 { sum += run(steps.across(n, dx)) * (u * (1 - v)) }
        if mask >> UInt8(dy) & 1 != 0 { sum += run(steps.across(n, dy)) * ((1 - u) * v) }
        if mask >> UInt8(across) & 1 != 0 { sum += run(steps.across(n, across)) * (u * v) }
        let l = simd_length(sum)
        return l > 0.2 ? sum / l : heading(from: p, goal: goal, size: size)
    }

    /// Length of the way in units, counting water, crowds and hugging walls as detours. Nil when there is no way or no field yet.
    public func distance(from p: SIMD3<Float>, goal: GoalID, size: SizeClass) -> Float? {
        guard let s = slot(goal) else { return nil }
        let i = s * 3 + Int(size.rawValue)
        guard let ways = waysOf(i) else { if wanted[i].load(ordering: .relaxed) == 0 { wanted[i].store(1, ordering: .relaxed) }; return nil }
        var n = surface.stand(p, size)
        guard n >= 0 else { return nil }
        let unit = Surface.cell / Float(Way.straight)
        if let far = lengths[i], far[n] < 65534 { return Float(far[n]) * unit }
        let c = Int(size.rawValue), crowd = planes[i].crowd ?? calm
        var sum: Int32 = 0, left = surface.nodes
        while left > 0 {
            let w = ways[n]
            if w == Way.arrived { return Float(sum) * unit }
            guard w != Way.none, surface.open[n * 3 + c] >> (w - 1) & 1 != 0 else { return nil }
            sum += Way.cost(Int(w) - 1) + price(n, c, crowd); n = surface.across(n, Int(w) - 1, giant: c == 2); left -= 1
        }
        return nil
    }

    @inline(__always) private static func unit(_ d: Int) -> SIMD2<Float> {
        SIMD2(Float(Way.dx(d)), Float(Way.dy(d))) * (d & 1 == 0 ? 1 : 0.70710678) }
    /// What a person pays for a cell beside a wall or a drop, so routes keep a body's width off corners. A price, not a ban: a
    /// narrow door costs a little more and stays open.
    static let wall: Int32 = 3
    /// A gap with walls on two opposite sides lets one body through at a time, and two streams meeting in it lock. So it costs as much as
    /// four units of open street: whoever has another way that is not much longer takes it.
    static let gap: Int32 = 40
    /// The most a cell may cost beyond the step and the water, or a single move would not fit in the ring.
    static let dearest: Int32 = 50
    /// The price of a cell by its open ways and the people in it.
    @inline(__always) private static func toll(_ open: UInt8, _ crowd: UInt8) -> Int32 {
        if open == 255 { return Int32(crowd) }
        return min(dearest, Int32(crowd) + wall + ((open | open >> 4) & 15 != 15 ? gap : 0)) }
    @inline(__always) private func price(_ n: Int, _ c: Int, _ crowd: UnsafeMutablePointer<UInt8>) -> Int32 {
        (surface.water[n] == 0 ? 0 : Way.wet) + (c == 0 ? Self.toll(surface.open[n * 3], crowd[n]) : Int32(crowd[n])) }
    /// Equal ways are told apart by the cell, not by a fixed order: crossing an open square, people then keep every direction
    /// instead of all following one edge.
    @inline(__always) private static func rank(_ n: Int, _ d: Int) -> Int { (d + (n & 15) * 5 + (n >> 4 & 15) * 3) & 7 }

    // MARK: Building

    public func refresh(_ solids: any Solids, work: Int) {
        var used = 0
        if portals.isStale {        // The whole surface was sampled after these fields were made.
            portals.rebuild(); for i in planes.indices where table[i] != nil { ask(i) }
        }
        for i in planes.indices where wanted[i].load(ordering: .relaxed) != 0 {
            wanted[i].store(0, ordering: .relaxed)
            if slots[i / 3].alive { ask(i) }
        }
        while used < work {
            if stage != .idle {
                let first = whole && table[plane] == nil, spent = advance(work - used)
                used += spent; ahead = first ? ahead + spent : max(-work, ahead - spent); continue
            }
            let next = waiting()
            // A large change takes long. Meanwhile a goal without any field gets one of the ground as it is, for half of the work:
            // whoever is sent there would stand still until then.
            if surface.isDrafting || repairs < planes.count, ahead <= 0, next >= 0, table[next] == nil {
                beginBuild(next); used += surface.nodes / 32; ahead += surface.nodes / 32; continue
            }
            if repairs < planes.count {
                // What was built since the change needs none.
                if table[repairs] != nil, doubtful[repairs] != 0 { let spent = beginRepair(repairs); used += spent; ahead = max(-work, ahead - spent) }
                repairs += 1; continue
            }
            if surface.isBehind(solids), !tookIn || next < 0 {
                if !surface.isDrafting { ahead = 0 }
                let (done, spent) = surface.takeIn(solids, limit: .max, work: work - used)
                used += spent; ahead = max(-work, ahead - spent); guard done else { break }
                portals.update()
                for i in planes.indices { doubtful[i] = table[i] == nil ? 0 : 1 }
                repairs = 0; tookIn = true
                used += 160
                continue
            }
            guard next >= 0 else { break }
            beginBuild(next); tookIn = false; used += surface.nodes / 32
        }
        lastWork = used
    }

    private func waiting() -> Int {
        var best = -1, first = UInt64.max
        for i in planes.indices where planes[i].asked != 0 {
            // Goals nobody can walk to yet come before those that merely moved.
            let key = planes[i].asked | (table[i] == nil ? 0 : 1 << 63)
            if key < first { first = key; best = i }
        }
        return best
    }

    private func place(_ i: Int, into pile: inout Pile) {
        let size = SizeClass(rawValue: UInt8(i % 3))!
        pile.count = 0
        for p in slots[i / 3].points {
            let n = surface.stand(near: p, size, reach: size == .giant ? 12 : 6, rise: size == .giant ? 6 : 1)
            if n >= 0, !pile.contains(Int32(n)) { pile.push(Int32(n)) }
        }
    }
    private func same(_ a: Pile, _ b: [Int32]) -> Bool {
        guard a.count == b.count else { return false }
        for i in 0..<a.count where a.base[i] != b[i] { return false }
        return true
    }

    private func beginBuild(_ i: Int) {
        planes[i].asked = 0; plane = i; whole = true; stage = .settle; front = 0
        let n = surface.nodes
        for k in 0..<n { distance[k] = Self.far }
        memset(way, 0, n)
        if slots[i / 3].crowded {
            if planes[i].crowd == nil { planes[i].crowd = spareCrowds.popLast() ?? Surface.reserve(surface.capacity * 256) }
            memcpy(planes[i].crowd!, crowdNow, n)
        }
        place(i, into: &trail)
        planes[i].goals.removeAll(keepingCapacity: true)
        for k in 0..<trail.count { let g = trail.base[k]; planes[i].goals.append(g); source(Int(g)) }
    }

    private func source(_ n: Int) { distance[n] = 0; way[n] = Way.arrived; seeds.push(0, Int32(n)) }

    /// Throw out every cell whose way led through something that changed; the rest of the field still holds.
    private func beginRepair(_ i: Int) -> Int {
        plane = i; whole = false; stage = .orphans; cursor = 0; front = 0
        if epoch == .max { memset(known, 0, surface.capacity * 1024); epoch = 0 }
        epoch += 1; visited.count = 0; recheck.count = 0
        let c = i % 3, ways = waysOf(i)!, list = surface.changed[c]
        // A field with an end does not look at changes in parts of the city it never went to.
        let ends = slots[i / 3].reach < Self.far
        for entry in list {
            let n = Int(entry & ~Surface.moved), w = ways[n]
            if ends, ways.index[n >> 8] == 0 { continue }
            // For people the price of a cell hangs on its ways, so with a changed way everything behind it is worked out again.
            if c == 0 || entry & Surface.moved != 0 || w == Way.none || (w < Way.arrived && surface.open[n * 3 + c] >> (w - 1) & 1 == 0) { orphan(n) }
            else { recheck.push(Int32(n)) }
        }
        place(i, into: &trail)
        if !same(trail, planes[i].goals) {
            for g in planes[i].goals where !trail.contains(g) { orphan(Int(g)) }
            for k in 0..<trail.count where ways[Int(trail.base[k])] != Way.arrived { orphan(Int(trail.base[k])) }
            planes[i].goals.removeAll(keepingCapacity: true)
            for k in 0..<trail.count { planes[i].goals.append(trail.base[k]) }
        }
        return list.count + 1
    }

    @inline(__always) private func orphan(_ n: Int) {
        guard known[n] != epoch else { return }
        known[n] = epoch; distance[n] = Self.far; way[n] = Way.none; visited.push(Int32(n))
    }

    private func advance(_ limit: Int) -> Int {
        let c = plane % 3, giant = c == 2, crowd = planes[plane].crowd ?? calm
        var used = 0
        if stage == .orphans {
            let ways = waysOf(plane)!
            while cursor < visited.count, used < limit {
                let n = Int(visited.base[cursor]); cursor += 1; used += 1
                var mask = surface.open[n * 3 + c]
                while mask != 0 {
                    let d = mask.trailingZeroBitCount; mask &= mask - 1
                    let m = surface.across(n, d, giant: giant)
                    if ways[m] == UInt8(d ^ 4) + 1 { orphan(m) }
                }
            }
            if cursor < visited.count { return used }
            stage = .border; cursor = 0; orphanCount = visited.count
            for g in planes[plane].goals where known[Int(g)] == epoch { source(Int(g)) }
        }
        if stage == .border {
            while cursor < orphanCount, used < limit {
                let n = Int(visited.base[cursor]); cursor += 1; used += 1
                if way[n] == Way.arrived { continue }
                var mask = surface.open[n * 3 + c]
                let toll = price(n, c, crowd)
                while mask != 0 {
                    let d = mask.trailingZeroBitCount; mask &= mask - 1
                    let m = surface.across(n, d, giant: giant), t = length(m, c, crowd)
                    guard t < Self.far else { continue }
                    let sum = t + Way.cost(d) + toll
                    if sum < distance[n] || (sum == distance[n] && Self.rank(n, d) < Self.rank(n, Int(way[n]) - 1)) { distance[n] = sum; way[n] = UInt8(d) + 1 }
                }
                if distance[n] < Self.far { seeds.push(distance[n], Int32(n)) }
            }
            if cursor < orphanCount { return used }
            for k in 0..<recheck.count { let n = Int(recheck.base[k]), t = length(n, c, crowd); if t < Self.far { seeds.push(t, Int32(n)) } }
            stage = .settle
        }
        used += whole ? settle(limit - used, c, crowd) { [distance] n in distance[n] } : settle(limit - used, c, crowd) { [self] n in length(n, c, crowd) }
        return used
    }

    /// Distance of a cell the repair has not met: follow its way until something known, and remember all of it. It is the old
    /// distance even where the way leads through cells already brought nearer; the news reaches this cell in its turn.
    @inline(__always) private func length(_ n: Int, _ c: Int, _ crowd: UnsafeMutablePointer<UInt8>) -> Int32 {
        known[n] == epoch ? distance[n] : follow(n, c, crowd) }

    @inline(never) private func follow(_ start: Int, _ c: Int, _ crowd: UnsafeMutablePointer<UInt8>) -> Int32 {
        let ways = waysOf(plane)!
        var n = start, sum: Int32 = 0
        trail.count = 0
        while known[n] != epoch {
            let w = ways[n]
            known[n] = epoch; way[n] = w; visited.push(Int32(n))
            if w == Way.none { before[n] = Self.far; distance[n] = Self.far; break }
            if w == Way.arrived { before[n] = 0; distance[n] = 0; break }
            trail.push(Int32(n)); n = surface.across(n, Int(w) - 1, giant: c == 2)
        }
        sum = before[n]
        while trail.count > 0 {
            trail.count -= 1
            let m = Int(trail.base[trail.count])
            sum = min(Self.far, sum + Way.cost(Int(way[m]) - 1) + price(m, c, crowd)); before[m] = sum; distance[m] = sum
        }
        return sum
    }

    /// Spread outwards from the seeds, nearest first. Whole numbers and a fixed rule for ties make the result independent of the
    /// order, so a repaired field equals a new one bit for bit.
    @inline(__always) private func settle(_ limit: Int, _ c: Int, _ crowd: UnsafeMutablePointer<UInt8>, _ length: (Int) -> Int32) -> Int {
        // Everything the loop touches is copied out of the object: checked access to a class costs more than the work itself.
        let steps = surface.steps(giant: c == 2), open = surface.open, water = surface.water, distance = distance, way = way
        var used = 0, ring = ring, seeds = seeds, front = front; let reach = slots[plane / 3].reach
        defer { self.ring = ring; self.seeds = seeds; self.front = front }
        while used < limit {
            var n = 0, t = Self.far
            if ring.bits != 0 { t = front + ring.gap(from: front) }
            if min(t, seeds.count > 0 ? seeds.top : Self.far) > reach { ring.clear(); seeds.count = 0; let cost = commitCost; commit(); return used + cost }
            if seeds.count > 0, seeds.top <= t {
                (t, n) = seeds.pop()
            } else if t < Self.far {
                n = ring.pop(t)
            } else { let cost = commitCost; commit(); return used + cost }
            front = t
            guard distance[n] == t else { continue }
            used += 1
            let plain = steps.plain(n)
            var mask = open[n * 3 + c]
            while mask != 0 {
                let d = mask.trailingZeroBitCount; mask &= mask - 1
                let m = plain ? n + Way.dx(d) + Way.dy(d) << 4 : steps.around(n, d), old = length(m)
                if old < t + Way.cost(d) { continue }
                let sum = t + Way.cost(d) + (water[m] == 0 ? 0 : Way.wet) + (c == 0 ? Self.toll(open[m * 3], crowd[m]) : Int32(crowd[m]))
                if sum < old { distance[m] = sum; way[m] = UInt8(d ^ 4) + 1; ring.push(sum, Int32(m)) }
                else if sum == old, way[m] != Way.arrived, Self.rank(m, d ^ 4) < Self.rank(m, Int(way[m]) - 1) { way[m] = UInt8(d ^ 4) + 1 }
            }
        }
        return used
    }

    /// A repair touches only the cells it met; a new field is written out whole.
    private var commitCost: Int { whole ? surface.nodes / 64 : visited.count / 4 }

    /// A blank block, and back with it.
    private func take() -> Int32 {
        if freeBlocks.count > 0 { freeBlocks.count -= 1; return freeBlocks.base[freeBlocks.count] }
        precondition(blockCount < Self.mostBlocks, "too many path fields for the city"); blockCount += 1; return Int32(blockCount - 1)
    }
    private func drop(_ b: inout Int32) { memset(blocks + Int(b) << 7, 0, 128); freeBlocks.push(b); b = 0 }

    private func commit() {
        stage = .idle
        let n = surface.nodes
        if table[plane] == nil { table[plane] = spareIndex.popLast() ?? Surface.reserve(surface.capacity) }
        if slots[plane / 3].measured, lengths[plane] == nil { lengths[plane] = spareLengths.popLast() ?? Surface.reserve(surface.capacity * 256) }
        let index = table[plane]!, far = lengths[plane]
        if whole {
            for s in 0..<surface.sheets {
                let from = way + s << 8
                var any: UInt64 = 0
                from.withMemoryRebound(to: UInt64.self, capacity: 32) { for w in 0..<32 { any |= $0[w] } }
                if any == 0 { if index[s] != 0 { drop(&index[s]) }; continue }
                if index[s] == 0 { index[s] = take() }
                let to = blocks + Int(index[s]) << 7
                for k in 0..<128 { to[k] = from[2 * k] | from[2 * k + 1] << 4 }
            }
            if let far { for k in 0..<n { far[k] = distance[k] >= Self.far ? .max : UInt16(min(65534, distance[k])) } }
            fieldsBuilt += 1
        } else {
            for i in 0..<visited.count {
                let k = Int(visited.base[i]), shift = UInt8((k & 1) << 2), s = k >> 8
                if index[s] == 0 { if way[k] == 0 { if let far { far[k] = .max }; continue }; index[s] = take() }
                let at = blocks + (Int(index[s]) << 7 | (k & 255) >> 1); at.pointee = at.pointee & ~(15 << shift) | way[k] << shift
                if let far { far[k] = distance[k] >= Self.far ? .max : UInt16(min(65534, distance[k])) }
            }
            fieldsRepaired += 1
        }
        doubtful[plane] = 0
    }

    // MARK: For tests

    /// The way each node has been given, as stored.
    func ways(_ goal: GoalID, _ size: SizeClass) -> (Int) -> UInt8 {
        let p = waysOf(Int(goal.raw & 1023) * 3 + Int(size.rawValue))!
        return { p[$0] }
    }
}

// MARK: - Buffers that keep their size

/// A list that grows by doubling and never shrinks.
struct Pile {
    private(set) var base: UnsafeMutablePointer<Int32> = .allocate(capacity: 1024), room = 1024
    var count = 0
    var bytes: Int { room * 4 }
    @inline(__always) mutating func push(_ v: Int32) { if count == room { grow() }; base[count] = v; count += 1 }
    func contains(_ v: Int32) -> Bool { for i in 0..<count where base[i] == v { return true }; return false }
    @inline(never) private mutating func grow() {
        let b = UnsafeMutablePointer<Int32>.allocate(capacity: room * 2)
        b.update(from: base, count: count); base.deallocate(); base = b; room *= 2
    }
    func free() { base.deallocate() }
}

/// Open cells by distance, one pile for each value within reach of the front. The dearest single move costs 62, so 64 suffice.
private struct Ring {
    private let piles: UnsafeMutablePointer<Pile>
    private(set) var bits: UInt64 = 0
    init() { piles = .allocate(capacity: 64); for i in 0..<64 { (piles + i).initialize(to: Pile()) } }
    var bytes: Int { (0..<64).reduce(0) { $0 + piles[$1].bytes } }
    @inline(__always) mutating func push(_ t: Int32, _ n: Int32) { let k = Int(t & 63); piles[k].push(n); bits |= 1 << UInt64(k) }
    @inline(__always) func gap(from t: Int32) -> Int32 {
        let k = UInt64(t & 63); return Int32((bits >> k | bits << ((64 - k) & 63)).trailingZeroBitCount) }
    @inline(__always) mutating func pop(_ t: Int32) -> Int {
        let k = Int(t & 63); piles[k].count -= 1
        if piles[k].count == 0 { bits &= ~(1 << UInt64(k)) }
        return Int(piles[k].base[piles[k].count])
    }
    mutating func clear() { for i in 0..<64 { piles[i].count = 0 }; bits = 0 }
    func free() { for i in 0..<64 { piles[i].free() }; piles.deallocate() }
}

/// Smallest first; equal keys by number.
struct Heap {
    private var base: UnsafeMutablePointer<Int64> = .allocate(capacity: 1024), room = 1024
    var count = 0
    var bytes: Int { room * 8 }
    @inline(__always) var top: Int32 { Int32(truncatingIfNeeded: base[0] >> 32) }
    mutating func push(_ key: Int32, _ n: Int32) {
        if count == room {
            let b = UnsafeMutablePointer<Int64>.allocate(capacity: room * 2)
            b.update(from: base, count: count); base.deallocate(); base = b; room *= 2
        }
        let v = Int64(key) << 32 | Int64(n)
        var i = count; count += 1
        while i > 0, base[(i - 1) / 2] > v { base[i] = base[(i - 1) / 2]; i = (i - 1) / 2 }
        base[i] = v
    }
    mutating func pop() -> (Int32, Int) {
        let first = base[0]; count -= 1
        let v = base[count]; var i = 0
        while 2 * i + 1 < count {
            var k = 2 * i + 1
            if k + 1 < count, base[k + 1] < base[k] { k += 1 }
            if base[k] >= v { break }
            base[i] = base[k]; i = k
        }
        base[i] = v
        return (Int32(truncatingIfNeeded: first >> 32), Int(first & 0xFFFF_FFFF))
    }
    func free() { base.deallocate() }
}

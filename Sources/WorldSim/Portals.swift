import Foundation
import simd

/// Which parts of the city hang together, and long routes between them.
///
/// Each tile falls into regions, patches a body can cross without leaving the tile. Regions meet where cells on a tile's rim open
/// into the next. Joined up they give every region an island number: two places are connected exactly when the numbers agree, so
/// "no way" costs two reads and stays remembered until an edit joins the islands.
public final class Portals {
    private struct Door { var from: UInt16, to: UInt16, tile: Int32, node: Int32, way: UInt8 }

    let surface: Surface
    /// Region within the tile by class, from 1; 0 where the class does not fit.
    private let region: UnsafeMutablePointer<UInt16>
    private var counts: [[Int32]], bases: [[Int32]], doors: [[[Door]]]
    private var islands: [[Int32]] = [[], [], []], stale: [UInt8], staleTiles: [Int32] = []
    private var stack = Pile()

    // Scratch for routes.
    private var cost: [Float] = [], from: [Int32] = [], through: [Int32] = [], seen: [UInt32] = [], epoch: UInt32 = 0
    private var heap = Heap(), chain = Pile(), cells = Pile()
    private let local: UnsafeMutablePointer<Int32>, step: UnsafeMutablePointer<UInt8>

    /// Rises whenever islands may have changed.
    public private(set) var version: UInt64 = 0

    init(surface: Surface) {
        self.surface = surface
        region = Surface.reserve(surface.capacity * 256 * 3)
        counts = Array(repeating: Array(repeating: 0, count: surface.tiles), count: 3); bases = counts
        doors = Array(repeating: Array(repeating: [], count: surface.tiles), count: 3)
        stale = Array(repeating: 0, count: surface.tiles)
        local = Surface.reserve(1024); step = Surface.reserve(1024)
        rebuild()
    }
    /// The surface these portals describe, by its count of rebuilds.
    private var built = 0
    var isStale: Bool { built != surface.rebuilds }

    /// Label every tile and find every door. `update` alone would leave the tiles without a change unlabelled.
    func rebuild() {
        for c in 0..<3 { for t in 0..<surface.tiles { label(t, c) }; for t in 0..<surface.tiles { join(t, c) }; settle(c) }
        built = surface.rebuilds; version += 1
    }
    deinit { region.deallocate(); local.deallocate(); step.deallocate(); stack.free(); heap.free(); chain.free(); cells.free() }

    var bytes: Int {
        var b = surface.nodes * 6 + stack.bytes + chain.bytes + cells.bytes + heap.bytes + cost.capacity * 16
        for c in 0..<3 { b += surface.tiles * 24 + islands[c].capacity * 16; for t in 0..<surface.tiles { b += doors[c][t].capacity * MemoryLayout<Door>.stride + 32 } }
        return b
    }

    func doorCount(_ size: SizeClass) -> Int { doors[Int(size.rawValue)].reduce(0) { $0 + $1.count } }
    func regionCount(_ size: SizeClass) -> Int { islands[Int(size.rawValue)].count }

    // MARK: Asking

    @inline(__always) private func global(_ n: Int, _ c: Int) -> Int {
        let r = region[n * 3 + c]
        return r == 0 ? -1 : Int(bases[c][Int(surface.sheetTile[n >> 8])]) + Int(r) - 1
    }
    /// The island a node lies on, or -1.
    func island(_ n: Int, _ size: SizeClass) -> Int32 {
        guard n >= 0 else { return -1 }
        let g = global(n, Int(size.rawValue)); return g < 0 ? -1 : islands[Int(size.rawValue)][g]
    }
    /// Is there any way at all? Exact, and as cheap as finding the two cells.
    public func connected(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ size: SizeClass) -> Bool {
        let i = island(surface.stand(a, size), size); return i >= 0 && i == island(surface.stand(b, size), size) }

    /// A walkable polyline from `a` to `b` for the few who travel alone: vehicles off their lanes, giants. False when there is no
    /// way. Close to the shortest, not the shortest; `out` keeps its memory from call to call.
    public func route(from a: SIMD3<Float>, to b: SIMD3<Float>, size: SizeClass, into out: inout [SIMD3<Float>]) -> Bool {
        out.removeAll(keepingCapacity: true)
        let s = surface.stand(a, size), e = surface.stand(b, size), c = Int(size.rawValue)
        guard s >= 0, e >= 0, island(s, size) == island(e, size) else { return false }
        plan(s, e, c)
        // Cell by cell through the chain of doors, each leg inside one region.
        cells.count = 0; cells.push(Int32(s))
        var at = s
        for i in 0..<chain.count {
            let door = doors[c][Int(chain.base[i] >> 12)][Int(chain.base[i] & 4095)]
            at = leg(at, c, toward: i + 1 < chain.count ? spot(exit(chain.base[i + 1], c), c) : spot(e, c)) { n in
                // Any cell that opens into the same next region will do.
                let mask = self.surface.open[n * 3 + c]
                for d in stride(from: 0, to: 8, by: 2) where mask >> UInt8(d) & 1 != 0 {
                    let m = self.surface.across(n, d, giant: c == 2)
                    if self.surface.sheetTile[m >> 8] == door.tile, self.region[m * 3 + c] == door.to { return m }
                }
                return -1
            }
        }
        _ = leg(at, c, toward: spot(e, c)) { $0 == e ? $0 : -1 }
        // Pull the string tight.
        var i = 0
        out.append(surface.position(of: s, size: size))
        while i < cells.count - 1 {
            var j = i + 1, reach = 1
            while i + reach < cells.count, clear(Int(cells.base[i]), Int(cells.base[i + reach]), c) { j = i + reach; reach *= 2 }
            reach /= 4
            while reach > 0 { if j + reach < cells.count, clear(Int(cells.base[i]), Int(cells.base[j + reach]), c) { j += reach }; reach /= 2 }
            out.append(surface.position(of: Int(cells.base[j]), size: size)); i = j
        }
        return true
    }

    private func spot(_ n: Int, _ c: Int) -> SIMD2<Float> { surface.spot(n, person: c == 0) }
    private func exit(_ key: Int32, _ c: Int) -> Int { Int(doors[c][Int(key >> 12)][Int(key & 4095)].node) }

    /// Best chain of doors over the regions.
    private func plan(_ s: Int, _ e: Int, _ c: Int) {
        let regions = islands[c].count
        if seen.count < regions {
            let n = regions + regions / 2
            cost = Array(repeating: 0, count: n); from = Array(repeating: -1, count: n); through = from; seen = Array(repeating: 0, count: n); epoch = 0 }
        epoch &+= 1; if epoch == 0 { for i in seen.indices { seen[i] = 0 }; epoch = 1 }
        chain.count = 0; heap.count = 0
        let first = global(s, c), last = global(e, c), goal = spot(e, c)
        seen[first] = epoch; cost[first] = 0; from[first] = -1; through[first] = -1
        heap.push(0, Int32(first))
        while heap.count > 0, first != last {
            let g = heap.pop().1
            if g == last { break }
            let node = through[g] < 0 ? s : exit(through[g], c), here = spot(node, c), t = tile(of: g, c), mine = UInt16(g - Int(bases[c][t]) + 1)
            for k in doors[c][t].indices where doors[c][t][k].from == mine {
                let door = doors[c][t][k], h = Int(bases[c][Int(door.tile)]) + Int(door.to) - 1, q = spot(Int(door.node), c)
                let sum = cost[g] + simd_distance(here, q) + Surface.cell
                guard seen[h] != epoch || sum < cost[h] else { continue }
                seen[h] = epoch; cost[h] = sum; from[h] = Int32(g); through[h] = Int32(t) << 12 | Int32(k)
                heap.push(Int32((sum + simd_distance(q, goal)) * 64), Int32(h))
            }
        }
        var entry = last
        while entry != first { chain.push(through[entry]); entry = Int(from[entry]) }
        for i in 0..<chain.count / 2 { swap(&chain.base[i], &chain.base[chain.count - 1 - i]) }
    }

    private func tile(of g: Int, _ c: Int) -> Int {
        var lo = 0, hi = surface.tiles - 1
        while lo < hi { let m = (lo + hi + 1) / 2; if Int(bases[c][m]) <= g { lo = m } else { hi = m - 1 } }
        return lo
    }

    /// Walk inside one region until `arrive` names the node to go on from, favouring cells near `toward`.
    private func leg(_ start: Int, _ c: Int, toward: SIMD2<Float>, _ arrive: (Int) -> Int) -> Int {
        let tile = surface.sheetTile[start >> 8], mark = region[start * 3 + c]
        for i in 0..<1024 { local[i] = Fields.far }
        @inline(__always) func slot(_ n: Int) -> Int { Int(surface.sheetRank[n >> 8]) << 8 | n & 255 }
        heap.count = 0; local[slot(start)] = 0; step[slot(start)] = Way.arrived
        heap.push(Int32(simd_distance(spot(start, c), toward) * 10), Int32(start))
        while heap.count > 0 {
            let n = heap.pop().1, on = arrive(n)
            if on >= 0 {
                let tail = cells.count
                var m = n
                while step[slot(m)] != Way.arrived { cells.push(Int32(m)); m = surface.across(m, Int(step[slot(m)]) - 1, giant: c == 2) }
                for i in 0..<(cells.count - tail) / 2 { swap(&cells.base[tail + i], &cells.base[cells.count - 1 - i]) }
                if on != n { cells.push(Int32(on)) }
                return on
            }
            var mask = surface.open[n * 3 + c]
            while mask != 0 {
                let d = mask.trailingZeroBitCount; mask &= mask - 1
                let m = surface.across(n, d, giant: c == 2)
                guard surface.sheetTile[m >> 8] == tile, region[m * 3 + c] == mark else { continue }
                let sum = local[slot(n)] + Way.cost(d)
                if sum < local[slot(m)] { local[slot(m)] = sum; step[slot(m)] = UInt8(d ^ 4) + 1
                    heap.push(sum + Int32(simd_distance(spot(m, c), toward) * 10), Int32(m)) }
            }
        }
        preconditionFailure("a region's door cannot be reached from inside it")
    }

    /// Can a body go straight from one cell to the other? Follows the line through open ways only.
    private func clear(_ a: Int, _ b: Int, _ c: Int) -> Bool {
        let p = surface.column(a), q = surface.column(b), steps = max(abs(q.x - p.x), abs(q.y - p.y))
        guard steps > 0 else { return a == b }
        // Along a row, a column or a diagonal the way from cell to cell is the line itself, already tested.
        let own = p.x == q.x || p.y == q.y || abs(q.x - p.x) == abs(q.y - p.y)
        var n = a, x = p.x, y = p.y
        for i in 1...steps {
            let tx = p.x + Int((Float((q.x - p.x) * i) / Float(steps)).rounded()), ty = p.y + Int((Float((q.y - p.y) * i) / Float(steps)).rounded())
            guard let d = (0..<8).first(where: { Way.dx($0) == tx - x && Way.dy($0) == ty - y }) else { return false }
            // Off the lattice's own lines a body strays from the cells' middles, so there must be room on every side.
            guard surface.open[n * 3 + c] >> UInt8(d) & 1 != 0,
                  own ? c != 0 || surface.anchor[n] == 0 : (c == 2 ? surface.open[n * 3 + 2] == 255 : surface.fit[n] >> UInt8(6 + c) & 1 != 0) else { return false }
            n = surface.across(n, d, giant: c == 2); x = tx; y = ty
        }
        return n == b && (c != 0 || surface.anchor[b] == 0)
    }

    // MARK: Building

    /// Take in what the surface changed in its last update.
    func update() {
        for c in 0..<3 where !surface.changed[c].isEmpty {
            for entry in surface.changed[c] {
                let t = surface.sheetTile[Int(entry & ~Surface.moved) >> 8]
                if stale[Int(t)] == 0 { stale[Int(t)] = 1; staleTiles.append(t) }
            }
            let hit = staleTiles.count
            for i in 0..<hit { label(Int(staleTiles[i]), c) }
            // Neighbours name this tile's regions in their doors.
            for i in 0..<hit {
                let t = Int(staleTiles[i]), x = t % surface.columns
                for (o, inside) in [(1, x + 1 < surface.columns), (-1, x > 0), (surface.columns, t + surface.columns < surface.tiles), (-surface.columns, t >= surface.columns)]
                where inside && stale[t + o] == 0 { stale[t + o] = 1; staleTiles.append(Int32(t + o)) }
            }
            for t in staleTiles { join(Int(t), c); stale[Int(t)] = 0 }
            staleTiles.removeAll(keepingCapacity: true)
            settle(c)
        }
        version += 1
    }

    private func label(_ t: Int, _ c: Int) {
        for r in 0..<Surface.floors { let s = surface.directory[t * Surface.floors + r]; if s >= 0 { for i in 0..<256 { region[(Int(s) << 8 | i) * 3 + c] = 0 } } }
        var next: UInt16 = 0
        for r in 0..<Surface.floors {
            let s = surface.directory[t * Surface.floors + r]; if s < 0 { break }
            for i in 0..<256 {
                let n = Int(s) << 8 | i
                guard surface.floor[n] != Surface.nothing, surface.fit[n] >> UInt8(c) & 1 != 0, region[n * 3 + c] == 0 else { continue }
                next += 1; region[n * 3 + c] = next; stack.count = 0; stack.push(Int32(n))
                while stack.count > 0 {
                    stack.count -= 1
                    let m = Int(stack.base[stack.count])
                    for d in stride(from: 0, to: 8, by: 2) where surface.open[m * 3 + c] >> UInt8(d) & 1 != 0 {
                        let k = surface.across(m, d, giant: c == 2)
                        if Int(surface.sheetTile[k >> 8]) == t, region[k * 3 + c] == 0 { region[k * 3 + c] = next; stack.push(Int32(k)) }
                    }
                }
            }
        }
        counts[c][t] = Int32(next)
    }

    /// One door for each pair of regions that touch, at the middle of where they do.
    private func join(_ t: Int, _ c: Int) {
        doors[c][t].removeAll(keepingCapacity: true)
        for r in 0..<Surface.floors {
            let s = surface.directory[t * Surface.floors + r]; if s < 0 { break }
            for d in stride(from: 0, to: 8, by: 2) {
                var run = 0, first = 0
                for i in 0..<16 {
                    let cell = d == 0 ? i << 4 | 15 : (d == 4 ? i << 4 : (d == 2 ? 15 << 4 | i : i)), n = Int(s) << 8 | cell
                    guard surface.floor[n] != Surface.nothing, surface.open[n * 3 + c] >> UInt8(d) & 1 != 0 else { run = 0; continue }
                    let m = surface.across(n, d, giant: c == 2), a = region[n * 3 + c], b = region[m * 3 + c]
                    assert(a > 0 && b > 0, "an open way joins two labelled cells")
                    if run > 0, let old = doors[c][t].last, old.from == a, old.to == b, old.way == UInt8(d) {
                        run += 1
                        let mid = first + run / 2
                        doors[c][t][doors[c][t].count - 1].node = Int32(Int(s) << 8 | (d == 0 ? mid << 4 | 15 : (d == 4 ? mid << 4 : (d == 2 ? 15 << 4 | mid : mid))))
                    } else {
                        run = 1; first = i
                        doors[c][t].append(Door(from: a, to: b, tile: surface.sheetTile[m >> 8], node: Int32(n), way: UInt8(d)))
                    }
                }
            }
        }
    }

    /// Number the regions through and find the islands.
    private func settle(_ c: Int) {
        var sum: Int32 = 0
        for t in 0..<surface.tiles { bases[c][t] = sum; sum += counts[c][t] }
        islands[c].removeAll(keepingCapacity: true)
        for i in 0..<sum { islands[c].append(i) }
        islands[c].withUnsafeMutableBufferPointer { up in
            func root(_ i: Int32) -> Int32 { var i = i; while up[Int(i)] != i { up[Int(i)] = up[Int(up[Int(i)])]; i = up[Int(i)] }; return i }
            for t in 0..<surface.tiles {
                let base = bases[c][t]
                doors[c][t].withUnsafeBufferPointer { list in
                    for door in list {
                        let a = root(base + Int32(door.from) - 1), b = root(bases[c][Int(door.tile)] + Int32(door.to) - 1)
                        if a != b { up[Int(max(a, b))] = min(a, b) }
                    }
                }
            }
            for i in up.indices { up[i] = root(Int32(i)) }
        }
    }
}

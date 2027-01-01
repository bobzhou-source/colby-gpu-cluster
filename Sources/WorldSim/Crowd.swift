import simd
import VoxelEngine

// How far a body is from the nearest wall, and the fields that carry density and mood. Ways to goals are in Fields.swift.
// Everything here shares one lattice of half-unit cells.

/// Where a person can stand: walkable cells with their height and the distance to the nearest wall or drop,
/// found by walking outward from known ground, so sealed rooms never appear, and roofs only where `extend` is told of one. Two
/// storeys per cell.
final class Footing {
    static let cell: Float = 0.5, step: Float = 0.35, wade: Float = 0.3, tile = 16
    /// Nodes are lattice cells, followed by tiles of 256 cells for second storeys.
    let low: SIMD2<Float>, width, depth, base, nodes: Int
    let view: View
    private(set) var revision = 0
    private let upperTiles: Int
    private var upperUsed = 0, nextUpper = 0
    /// Per tile: roof cells in the base layer and live cells in the second layer.
    /// Either makes clearance height-sensitive here and in the eight adjacent tiles.
    private var levels: [SIMD2<UInt16>]
    private let raw: UnsafeMutablePointer<Int16>, queue: UnsafeMutablePointer<Int32>
    /// For the ways back: the roomy cell nearest in each cell's own column, scratch for one column, the span of columns that changed by row.
    private let nearestRow: UnsafeMutablePointer<Int16>, column, rowLow, rowHigh: UnsafeMutablePointer<Int32>
    private var farthest = 0

    struct View: @unchecked Sendable {
        let low: SIMD2<Float>, width, depth, base, tilesAcross: Int
        /// Height of the surface, or -infinity where nobody can stand.
        let z: UnsafeMutablePointer<Float16>
        /// Distance to the nearest wall or edge in 1/256 unit.
        let clear: UnsafeMutablePointer<Int16>
        /// Off the surface: the way back to it.
        let back: UnsafeMutablePointer<SIMD2<Int8>>
        /// First node of a tile's second storey, or -1. -2: a neighbouring tile has one, so look carefully here too.
        let upper: UnsafeMutablePointer<Int32>
        /// Found from a roof: no way leads there from the street, and nobody is sent there as the nearest ground.
        let high: UnsafeMutablePointer<Bool>

        @inline(__always) func cellOf(_ p: SIMD2<Float>) -> Int {
            let q = simd_clamp(simd_int((p - low) * (1 / Footing.cell)), .zero, SIMD2(Int32(width - 1), Int32(depth - 1)))
            return Int(q.y) &* width &+ Int(q.x)
        }
        /// The storey of `cell` within a step of `height`, or -1.
        @inline(__always) func node(_ cell: Int, _ height: Float) -> Int {
            if abs(Float(z[cell]) - height) <= Footing.step { return cell }
            let x = cell % width, y = cell / width
            let t = upper[(y >> 4) * tilesAcross + (x >> 4)]
            guard t >= 0 else { return -1 }
            let n = Int(t) + (y & 15) << 4 + (x & 15)
            return abs(Float(z[n]) - height) <= Footing.step ? n : -1
        }
        @inline(__always) func center(_ cell: Int) -> SIMD2<Float> { low + (SIMD2(Float(cell % width), Float(cell / width)) + 0.5) * Footing.cell }

        /// Distance to the nearest wall and the direction away from it.
        @inline(__always) func clearance(_ p: SIMD2<Float>, _ height: Float) -> (d: Float, away: SIMD2<Float>) {
            let q = simd_clamp((p - low) * (1 / Footing.cell) - 0.5, .zero, SIMD2(Float(width) - 1.001, Float(depth) - 1.001))
            let whole = simd_int(q), x = Int(whole.x), y = Int(whole.y), f = q - simd_float(whole), i = y &* width &+ x
            var a: Float, b: Float, c: Float, d: Float
            if upper[(y >> 4) &* tilesAcross &+ (x >> 4)] == -1 {
                a = Float(clear[i]); b = Float(clear[i &+ 1]); c = Float(clear[i &+ width]); d = Float(clear[i &+ width &+ 1])
            } else {
                @inline(__always) func at(_ i: Int) -> Float { let n = node(i, height); return n < 0 ? -64 : Float(clear[n]) }
                a = at(i); b = at(i &+ 1); c = at(i &+ width); d = at(i &+ width &+ 1)
            }
            let e = (b - a), g = (d - c), lower = a + e * f.x, higher = c + g * f.x
            let slope = SIMD2(e + (g - e) * f.y, higher - lower), l = simd_length_squared(slope)
            return ((lower + (higher - lower) * f.y) * (1 / 256), l > 1e-3 ? slope * (1 / l.squareRoot()) : .zero)
        }
    }

    init(low: SIMD2<Float>, high: SIMD2<Float>, upperTiles: Int = 256) {
        self.low = low; self.upperTiles = upperTiles
        tileCell = .allocate(capacity: upperTiles); tileCell.initialize(repeating: -1, count: upperTiles)
        width = Int(((high.x - low.x) / Self.cell).rounded(.up)); depth = Int(((high.y - low.y) / Self.cell).rounded(.up))
        base = width * depth; nodes = base + upperTiles * 256
        let across = (width + 15) / 16, tiles = across * ((depth + 15) / 16)
        levels = .init(repeating: .zero, count: tiles)
        view = View(low: low, width: width, depth: depth, base: base, tilesAcross: across, z: .allocate(capacity: nodes),
                    clear: .allocate(capacity: nodes), back: .allocate(capacity: base), upper: .allocate(capacity: tiles), high: .allocate(capacity: nodes))
        view.high.initialize(repeating: false, count: nodes)
        view.z.initialize(repeating: -.infinity, count: nodes); view.clear.initialize(repeating: -64, count: nodes)
        view.back.initialize(repeating: .zero, count: base); view.upper.initialize(repeating: -1, count: tiles)
        raw = .allocate(capacity: nodes); raw.initialize(repeating: -64, count: nodes)
        queue = .allocate(capacity: nodes); queue.initialize(repeating: 0, count: nodes)
        nearestRow = .allocate(capacity: base); nearestRow.initialize(repeating: -2, count: base)
        column = .allocate(capacity: depth); rowLow = .allocate(capacity: depth); rowHigh = .allocate(capacity: depth)
        column.initialize(repeating: 0, count: depth); rowLow.initialize(repeating: 0, count: depth); rowHigh.initialize(repeating: 0, count: depth)
    }
    deinit { view.z.deallocate(); view.clear.deallocate(); view.back.deallocate(); view.upper.deallocate(); view.high.deallocate(); raw.deallocate(); queue.deallocate(); tileCell.deallocate(); nearestRow.deallocate(); column.deallocate(); rowLow.deallocate(); rowHigh.deallocate() }

    var bytes: Int { nodes * (2 + 2 + 2 + 4 + 1) + base * 4 + depth * 12 + levels.count * 4 }

    func save(_ w: inout SurveyWriter) {
        let used = base + upperUsed * 256, tiles = view.tilesAcross * ((depth + 15) / 16)
        for v in [width, depth, upperTiles, upperUsed, farthest] { w.put(v) }
        w.put(view.z, used); w.put(view.clear, used); w.put(raw, used); w.put(view.high, used); w.put(view.back, base); w.put(nearestRow, base); w.put(view.upper, tiles); w.put(tileCell, upperUsed)
        w.put(levels, tiles)
    }
    /// False leaves a footing nobody may use.
    func load(_ r: inout SurveyReader) -> Bool {
        let tiles = view.tilesAcross * ((depth + 15) / 16)
        guard r.get() == width, r.get() == depth, r.get() == upperTiles, let more = r.get(), let far = r.get(), 0...upperTiles ~= more, far >= 0, far <= width + depth else { return false }
        let used = base + more * 256
        guard r.get(view.z, used), r.get(view.clear, used), r.get(raw, used), r.get(UnsafeMutableRawPointer(view.high).assumingMemoryBound(to: UInt8.self), used), r.get(view.back, base), r.get(nearestRow, base), r.get(view.upper, tiles), r.get(tileCell, more) else { return false }
        for t in 0..<tiles { let u = Int(view.upper[t]); guard u == -1 || u == -2 || (u >= base && u + 256 <= used && (u - base) % 256 == 0) else { return false } }
        guard r.get(&levels, tiles) else { return false }
        for i in 0..<more where tileCell[i] < -1 || Int(tileCell[i]) >= base { return false }
        while nextUpper < more && tileCell[nextUpper] >= 0 { nextUpper += 1 }
        for c in 0..<base where nearestRow[c] < -2 || Int(nearestRow[c]) >= depth { return false }
        upperUsed = more; farthest = far; revision += 1
        return true
    }

    /// Walk outward from `seeds` over the whole map.
    func bake(_ solids: any Solids, from seeds: [SIMD3<Float>]) {
        var count = 0
        for s in seeds { let c = view.cellOf([s.x, s.y]); if view.node(c, s.z) < 0, let n = settle(c, s.z, solids) { queue[count] = Int32(n); count += 1 } }
        flood(solids, count)
        measure(0, 0, width - 1, depth - 1); homeward(); revision += 1
    }

    /// Ground the first walk could not reach, such as an island that came or moved later. Answers which region is new, if any.
    /// `high`: the seeds lie on a roof.
    func extend(_ solids: any Solids, from seeds: [SIMD3<Float>], high: Bool = false) -> (low: SIMD2<Float>, high: SIMD2<Float>)? {
        var count = 0
        for s in seeds { let c = view.cellOf([s.x, s.y]); if view.node(c, s.z) < 0, let n = settle(c, s.z, solids, high: high) { queue[count] = Int32(n); count += 1 } }
        guard count > 0 else { return nil }
        let grown = flood(solids, count)
        measure(max(0, grown.0 - 9), max(0, grown.1 - 9), min(width - 1, grown.2 + 9), min(depth - 1, grown.3 + 9))
        homeward(max(0, grown.0 - 9), min(width - 1, grown.2 + 9)); revision += 1
        return (low + SIMD2(Float(grown.0), Float(grown.1)) * Self.cell, low + SIMD2(Float(grown.2 + 1), Float(grown.3 + 1)) * Self.cell)
    }

    /// Look again at a region the bricks changed in. Answers which region may stand differently now.
    @discardableResult func rebake(_ solids: any Solids, low a: SIMD2<Float>, high b: SIMD2<Float>) -> (low: SIMD2<Float>, high: SIMD2<Float>) {
        let c0 = view.cellOf(a - 0.75), c1 = view.cellOf(b + 0.75)
        let x0 = c0 % width, y0 = c0 / width, x1 = c1 % width, y1 = c1 / width
        for y in y0...y1 { for x in x0...x1 {
            let c = y * width + x, roof = view.high[c]; drop(c)
            if let u = upperNode(c), view.z[u] > -.infinity {
                drop(u); unmark(x, y, roof: roof, upper: u)
            } else if roof { unmark(x, y, roof: true, upper: nil) }
        } }
        var count = 0
        func border(_ x: Int, _ y: Int) {
            guard x >= 0, y >= 0, x < width, y < depth else { return }
            let c = y * width + x
            if view.z[c] > -.infinity { queue[count] = Int32(c); count += 1 }
            if let u = upperNode(c), view.z[u] > -.infinity { queue[count] = Int32(u); count += 1 }
        }
        for x in x0...x1 { border(x, y0 - 1); border(x, y1 + 1) }
        for y in y0...y1 { border(x0 - 1, y); border(x1 + 1, y) }
        let grown = flood(solids, count)
        measure(max(0, min(x0, grown.0) - 9), max(0, min(y0, grown.1) - 9), min(width - 1, max(x1, grown.2) + 9), min(depth - 1, max(y1, grown.3) + 9))
        homeward(max(0, min(x0, grown.0) - 9), min(width - 1, max(x1, grown.2) + 9)); revision += 1
        return (low + SIMD2(Float(min(x0, grown.0)), Float(min(y0, grown.1))) * Self.cell, low + SIMD2(Float(max(x1, grown.2) + 1), Float(max(y1, grown.3) + 1)) * Self.cell)
    }

    private func drop(_ n: Int) { view.high[n] = false; view.z[n] = -.infinity; view.clear[n] = -64; raw[n] = -64 }

    /// The roof over a lattice cell, or -1.
    func highNode(_ c: Int) -> Int {
        if view.high[c], view.z[c] > -.infinity { return c }
        if let u = upperNode(c), view.high[u], view.z[u] > -.infinity { return u }
        return -1
    }
    private func upperNode(_ c: Int) -> Int? {
        let x = c % width, y = c / width, t = view.upper[(y >> 4) * view.tilesAcross + (x >> 4)]
        return t >= 0 ? Int(t) + (y & 15) << 4 + (x & 15) : nil
    }

    private func place(_ node: Int) -> Int {    // The lattice cell of any node.
        if node < base { return node }
        let t = (node - base) / 256, i = (node - base) % 256
        return Int(tileCell[t]) + (i >> 4) * width + (i & 15)
    }
    private let tileCell: UnsafeMutablePointer<Int32>

    private func around(_ t: Int, _ visit: (Int) -> Void) {
        let w = view.tilesAcross, x = t % w, y = t / w
        for v in max(0, y - 1)...min((depth - 1) >> 4, y + 1) {
            for u in max(0, x - 1)...min(w - 1, x + 1) { visit(v * w + u) }
        }
    }

    private func mark(_ t: Int, upper: Bool) {
        if levels[t] == .zero { around(t) { i in if view.upper[i] == -1 { view.upper[i] = -2 } } }
        if upper { levels[t].y += 1 } else { levels[t].x += 1 }
    }

    /// An empty tile no longer changes clearance, even at its neighbours. Reuse its
    /// slot without moving other tiles: their node numbers may still name roof seats.
    private func unmark(_ x: Int, _ y: Int, roof: Bool, upper: Int?) {
        let t = (y >> 4) * view.tilesAcross + (x >> 4)
        if roof { levels[t].x -= 1 }
        if let upper {
            levels[t].y -= 1
            if levels[t].y == 0 {
                let slot = (upper - base) >> 8
                tileCell[slot] = -1; nextUpper = min(nextUpper, slot)
                while upperUsed > 0 && tileCell[upperUsed - 1] == -1 { upperUsed -= 1 }
                view.upper[t] = -2
            }
        }
        guard levels[t] == .zero else { return }
        around(t) { i in
            guard view.upper[i] == -2 else { return }
            view.upper[i] = -1
            around(i) { j in if levels[j] != .zero { view.upper[i] = -2 } }
        }
    }

    /// Try to stand in `cell` near `height`; adds the node when the ground, water and headroom allow it.
    private func settle(_ cell: Int, _ height: Float, _ solids: any Solids, high: Bool = false) -> Int? {
        let p = view.center(cell), s = solids.support([p.x, p.y, height + Self.step]).z
        guard s > height - Self.step, s < height + Self.step - 0.001 else { return nil }
        if let level = solids.water(at: p), level - s > Self.wade { return nil }
        let foot = SIMD3(p.x, p.y, s + 0.3)
        guard solids.press(on: foot, radius: 0.1, height: 0.4) == nil else { return nil }
        // One wide probe gives the distance to the wall: how far it is pushed is how much it overlapped.
        var d: Float = 4
        if let way = solids.press(on: foot, radius: 0.42, height: 0.84) {
            // The deepest push tells the nearest wall. One that points up or down hides whatever stands beside.
            if abs(way.z) < 0.01 { d = 0.42 - simd_length(SIMD2(way.x, way.y)) }
            else if let out = solids.depenetrate(foot, radius: 0.42, height: 0.84) { d = 0.42 - simd_length(SIMD2(out.x, out.y) - p) }
        }
        var n = cell
        if view.z[cell] > -.infinity {
            let x = cell % width, y = cell / width, t = (y >> 4) * view.tilesAcross + (x >> 4)
            if view.upper[t] < 0 {
                guard nextUpper < upperTiles else { return nil }
                view.upper[t] = Int32(base + nextUpper * 256); tileCell[nextUpper] = Int32((y & ~15) * width + (x & ~15))
                nextUpper += 1; upperUsed = max(upperUsed, nextUpper)
                while nextUpper < upperUsed && tileCell[nextUpper] >= 0 { nextUpper += 1 }
            }
            n = upperNode(cell)!
            guard view.z[n] == -.infinity else { return nil }
        }
        if high || n != cell { mark(((cell / width) >> 4) * view.tilesAcross + ((cell % width) >> 4), upper: n != cell) }
        view.high[n] = high; view.z[n] = Float16(s); raw[n] = Int16(max(-0.25, d) * 256)
        return n
    }

    @discardableResult private func flood(_ solids: any Solids, _ start: Int) -> (Int, Int, Int, Int) {
        var head = 0, tail = start, box = (width, depth, 0, 0)
        while head < tail {
            let n = Int(queue[head]), c = place(n), x = c % width, y = c / width, h = Float(view.z[n]); head += 1
            box = (min(box.0, x), min(box.1, y), max(box.2, x), max(box.3, y))
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let u = x + dx, v = y + dy
                guard u >= 0, v >= 0, u < width, v < depth, view.node(v * width + u, h) < 0, tail < nodes else { continue }
                // Two cells whose walls are nearer than the gap between them may have a thin wall in it.
                let q = view.center(v * width + u), p = view.center(c)
                if raw[n] < 90, solids.trace(from: [p.x, p.y, h + 0.4], to: [q.x, q.y, h + 0.4]) != nil { continue }
                if let m = settle(v * width + u, h, solids, high: view.high[n]) { queue[tail] = Int32(m); tail += 1 }
            }
        }
        return box
    }

    /// Spread the measured distances outward: down the map, then up.
    private func measure(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
        let straight = Int16(Self.cell * 256), across = Int16(Self.cell * 256 * 1.4142)
        func each(_ c: Int, _ f: (Int) -> Void) {
            if view.z[c] > -.infinity { f(c) }
            if let u = upperNode(c), view.z[u] > -.infinity { f(u) }
        }
        func relax(_ x: Int, _ y: Int, _ sign: Int, first: Bool) {
            each(y * width + x) { n in
                var d = first ? raw[n] : view.clear[n]; let h = Float(view.z[n])
                let reach = first ? [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, 1), (1, -1), (-1, -1)] : [(1, 0), (0, 1), (1, 1), (-1, 1)]
                for (dx, dy) in reach {
                    let u = x + dx, v = y + dy, step = dx != 0 && dy != 0 ? across : straight
                    let m = u < 0 || v < 0 || u >= width || v >= depth ? -1 : view.node(v * width + u, h)
                    if m < 0 { d = min(d, step / 2) } else if !first || dy < 0 || (dy == 0 && dx < 0) { d = min(d, view.clear[m] &+ step) }
                }
                view.clear[n] = min(d, 1024)
            }
        }
        for y in y0...y1 { for x in x0...x1 { relax(x, y, 1, first: true) } }
        for y in stride(from: y1, through: y0, by: -1) { for x in stride(from: x1, through: x0, by: -1) { relax(x, y, -1, first: false) } }
    }

    /// For every cell nobody can stand in, the direction of the nearest one with room to stand; of equals, the one that comes first.
    /// Each column knows its own nearest such cell, and a row chooses between columns, so an edit concerns few columns and few rows.
    func homeward() {
        for x in 0..<width { climb(x) }
        for c in 0..<base { point(c) }
    }

    /// The same answer after an edit that touched columns `x0...x1`.
    private func homeward(_ x0: Int, _ x1: Int) {
        rowLow.update(repeating: Int32.max, count: depth); rowHigh.update(repeating: -1, count: depth)
        for x in x0...x1 { climb(x) }
        // Whoever is concerned went, or will go, to one of these columns, and nobody goes further than `farthest`.
        let far = farthest
        for y in 0..<depth where rowHigh[y] >= 0 {
            for x in max(0, Int(rowLow[y]) - far)...min(width - 1, Int(rowHigh[y]) + far) { point(y * width + x) }
        }
    }

    /// The nearest roomy cell of the same column for each cell of it, and which rows see a change.
    private func climb(_ x: Int) {
        var last = -1
        for y in 0..<depth { if view.clear[y * width + x] > 80, !view.high[y * width + x] { last = y }; column[y] = Int32(last) }
        last = -1
        for y in stride(from: depth - 1, through: 0, by: -1) {
            let c = y * width + x; if view.clear[c] > 80, !view.high[c] { last = y }
            let above = Int(column[y])
            let best = above < 0 ? last : (last < 0 || y - above <= last - y ? above : last)
            if nearestRow[c] != Int16(best) { nearestRow[c] = Int16(best); rowLow[y] = min(rowLow[y], Int32(x)); rowHigh[y] = max(rowHigh[y], Int32(x)) }
        }
    }

    private func point(_ c: Int) {
        let x = c % width, y = c / width, line = y * width; var best = -1, d = Int.max, k = 0
        @inline(__always) func look(_ u: Int) {
            guard u >= 0, u < width else { return }
            let v = Int(nearestRow[line + u]); guard v >= 0 else { return }
            let e = k * k + (v - y) * (v - y), h = v * width + u
            if e < d || (e == d && h < best) { d = e; best = h }
        }
        while k < width, k * k <= d {
            look(x - k); if k > 0 { look(x + k) }
            k += 1
        }
        guard best >= 0, best != c else { view.back[c] = .zero; return }
        farthest = max(farthest, Int(Float(d).squareRoot()) + 1)
        let v = simd_normalize(SIMD2(Float(best % width - x), Float(best / width - y))) * 127
        view.back[c] = SIMD2(Int8(v.x), Int8(v.y))
    }
}

extension Footing {
    /// The lattice cell of any node, for a phase to read.
    struct Cells: @unchecked Sendable {
        let base, width: Int, tiles: UnsafeMutablePointer<Int32>
        @inline(__always) subscript(_ n: Int) -> Int {
            if n < base { return n }
            let i = n - base; return Int(tiles[i >> 8]) + ((i & 255) >> 4) * width + (i & 15)
        }
    }
    var cells: Cells { Cells(base: base, width: width, tiles: tileCell) }
    func cell(of node: Int) -> Int { place(node) }
}

/// Density and momentum of the crowd on the lattice: (people per square unit, momentum x, momentum y, infected per square unit).
/// Each body is spread over nine cells by a smooth kernel, so the lattice itself leaves no trace in the motion.
final class DensityField {
    /// The lattice slides under the crowd by a fresh fraction of a cell each step. Standing still, it would pull a tight
    /// crowd into its own rows and columns.
    private(set) var view: View
    static let strip = 16

    struct View: @unchecked Sendable {
        let low: SIMD2<Float>, width, depth: Int, cells: UnsafeMutablePointer<SIMD4<Float>>

        @inline(__always) static func weights(_ f: Float) -> SIMD3<Float> {
            SIMD3(0.5 * (0.5 - f) * (0.5 - f), 0.75 - f * f, 0.5 * (0.5 + f) * (0.5 + f))
        }
        /// Middle cell of the kernel and the offset from its centre, -0.5...0.5.
        @inline(__always) func locate(_ p: SIMD2<Float>) -> (Int, SIMD2<Float>) {
            let q = simd_clamp((p - low) * (1 / Footing.cell), SIMD2(1, 1), SIMD2(Float(width) - 1.01, Float(depth) - 1.01))
            let whole = simd_int(q)
            return (Int(whole.y) &* width &+ Int(whole.x), q - simd_float(whole) - 0.5)
        }
        @discardableResult @inline(__always) func add(_ p: SIMD2<Float>, _ value: SIMD4<Float>) -> Int {
            let (c, f) = locate(p), wx = Self.weights(f.x), wy = Self.weights(f.y), v = value * (1 / (Footing.cell * Footing.cell))
            for j in 0..<3 {
                let row = cells + (c + (j - 1) * width - 1), a = v * wy[j]
                row[0] += a * wx.x; row[1] += a * wx.y; row[2] += a * wx.z
            }
            return c
        }
        /// The field and its density gradient at a body, without the body's own share.
        @inline(__always) func around(_ p: SIMD2<Float>, without own: SIMD4<Float>) -> (value: SIMD4<Float>, slope: SIMD2<Float>) {
            let (c, f) = locate(p), wx = Self.weights(f.x), wy = Self.weights(f.y)
            let dx = SIMD3(f.x - 0.5, -2 * f.x, f.x + 0.5), dy = SIMD3(f.y - 0.5, -2 * f.y, f.y + 0.5)
            var sum = SIMD4<Float>.zero, gx: Float = 0, gy: Float = 0
            for j in 0..<3 {
                let row = cells + (c + (j - 1) * width - 1), a = row[0], b = row[1], d = row[2]
                let line = a * wx.x + b * wx.y + d * wx.z
                sum += line * wy[j]; gy += line.x * dy[j]
                gx += (a.x * dx.x + b.x * dx.y + d.x * dx.z) * wy[j]
            }
            let k = 1 / (Footing.cell * Footing.cell), sx = simd_length_squared(wx), sy = simd_length_squared(wy)
            sum -= own * (k * sx * sy)
            gx -= own.x * k * simd_dot(wx, dx) * sy; gy -= own.x * k * simd_dot(wy, dy) * sx
            return (sum, SIMD2(gx, gy) * (1 / Footing.cell))
        }
        /// A plain blend of four cells, for looking ahead.
        @inline(__always) func glance(_ p: SIMD2<Float>) -> SIMD4<Float> {
            let q = simd_clamp((p - low) * (1 / Footing.cell) - 0.5, .zero, SIMD2(Float(width) - 1.01, Float(depth) - 1.01))
            let whole = simd_int(q), x = Int(whole.x), y = Int(whole.y), f = q - simd_float(whole), r = cells + (y * width + x)
            let a = r[0] + (r[1] - r[0]) * f.x, b = r[width] + (r[width + 1] - r[width]) * f.x
            return a + (b - a) * f.y
        }
    }

    // On a sparse map, remember each kernel by grid-order slot. Clear them serially
    // (they may overlap) before the next splat. Giants and movers require a full clear.
    private let centres: UnsafeMutablePointer<Int32>, limit: Int
    private var used = 0
    init(_ footing: Footing, capacity: Int) {
        limit = min(capacity, footing.base / 64)
        centres = .allocate(capacity: limit); centres.initialize(repeating: -1, count: limit)
        view = View(low: footing.low, width: footing.width, depth: footing.depth, cells: .allocate(capacity: footing.base))
        view.cells.initialize(repeating: .zero, count: footing.base)
    }
    deinit { view.cells.deallocate(); centres.deallocate() }
    func clear(count: Int, shadows: Bool) -> UnsafeMutablePointer<Int32>? {
        let d = view
        if used < 0 { d.cells.update(repeating: .zero, count: d.width * d.depth) }
        else {
            for k in 0..<used where centres[k] >= 0 {
                let c = Int(centres[k])
                for y in -1...1 {
                    let row = d.cells + (c + y * d.width)
                    row[-1] = .zero; row[0] = .zero; row[1] = .zero
                }
            }
        }
        used = shadows || count > limit ? -1 : count
        return used < 0 ? nil : centres
    }
    func slide(_ footing: Footing, _ x: Float, _ y: Float) {
        view = View(low: footing.low - SIMD2(x, y) * Footing.cell, width: view.width, depth: view.depth, cells: view.cells)
    }
    var bytes: Int { view.width * view.depth * 16 + limit * 4 }
}

/// Moods that spread through streets and fade, on two-unit cells: (fear, noise, infection, scent of the living).
final class MoodField {
    static let cell: Float = 2
    let width, depth: Int
    private let low: SIMD2<Float>
    private(set) var now: UnsafeMutablePointer<SIMD4<Float>>
    private var then: UnsafeMutablePointer<SIMD4<Float>>
    /// What bodies and events put in since the last spread.
    let given: UnsafeMutablePointer<SIMD4<Float>>
    /// How open a cell is, 0...1. Moods pass between cells as freely as the narrower of the two.
    private let open: UnsafeMutablePointer<Float>
    private(set) var hasStreets = false
    /// Share handed to neighbours and share lost, each spread (ten a second).
    private let spread: SIMD4<Float>, fade: SIMD4<Float>
    static let moods = (spread: SIMD4<Float>(0.17, 0.22, 0.03, 0.22), fade: SIMD4<Float>(0.05, 0.10, 0.006, 0.012))
    /// The same machine carries word of who is coming: people heading (+x, -x, +y, -y), known some eight units away.
    static let streams = (spread: SIMD4<Float>(repeating: 0.22), fade: SIMD4<Float>(repeating: 0.05))

    init(_ footing: Footing, _ rates: (spread: SIMD4<Float>, fade: SIMD4<Float>) = MoodField.moods) {
        (spread, fade) = rates
        low = footing.low; width = (footing.width + 3) / 4; depth = (footing.depth + 3) / 4
        let n = width * depth
        now = .allocate(capacity: n); then = .allocate(capacity: n); given = .allocate(capacity: n); open = .allocate(capacity: n)
        now.initialize(repeating: .zero, count: n); then.initialize(repeating: .zero, count: n); given.initialize(repeating: .zero, count: n); open.initialize(repeating: 0, count: n)
        survey(footing)
    }
    deinit { now.deallocate(); then.deallocate(); given.deallocate(); open.deallocate() }
    var bytes: Int { width * depth * 52 }

    func survey(_ footing: Footing) {
        survey(footing, low: footing.low, high: footing.low + SIMD2(Float(footing.width), Float(footing.depth)) * Footing.cell)
    }
    /// How open the cells of one region are now.
    func survey(_ footing: Footing, low a: SIMD2<Float>, high b: SIMD2<Float>) {
        let p = cellOf(a - 4), q = cellOf(b + 4), z = footing.view.z
        for y in p / width...q / width { for x in p % width...q % width {
            var n: Float = 0
            for v in y * 4..<min(footing.depth, y * 4 + 4) { for u in x * 4..<min(footing.width, x * 4 + 4) where z[v * footing.width + u] > -.infinity && !footing.view.high[v * footing.width + u] { n += 1 / 16 } }
            open[y * width + x] = n
            if n > 0 { hasStreets = true }
        } }
    }

    @inline(__always) func cellOf(_ p: SIMD2<Float>) -> Int {
        let q = (p - low) * (1 / Self.cell)
        return min(depth - 1, max(0, Int(q.y))) * width + min(width - 1, max(0, Int(q.x)))
    }

    func spread(_ workers: Workers) {
        // Without any surveyed street every output is zero, including after an alarm.
        guard hasStreets else { given.update(repeating: .zero, count: width * depth); return }
        let now = now, then = then, given = given, open = open, width = width, depth = depth, spread = spread, keep = 1 - fade
        workers.run((depth + 15) / 16) { part in
            for y in part * 16..<min(depth, part * 16 + 16) { for x in 0..<width {
                let c = y * width + x, o = open[c]
                guard o > 0 else { then[c] = .zero; given[c] = .zero; continue }
                let here = now[c]; var flow = SIMD4<Float>.zero
                if x > 0 { flow += (now[c - 1] - here) * min(o, open[c - 1]) }
                if x + 1 < width { flow += (now[c + 1] - here) * min(o, open[c + 1]) }
                if y > 0 { flow += (now[c - width] - here) * min(o, open[c - width]) }
                if y + 1 < depth { flow += (now[c + width] - here) * min(o, open[c + width]) }
                then[c] = (here + flow / max(o, 0.25) * 0.8 * spread + given[c]) * keep
                given[c] = .zero
            } }
        }
        swap(&self.now, &self.then)
    }

    var view: View { View(low: low, width: width, depth: depth, now: now, open: open) }
    struct View: @unchecked Sendable {
        let low: SIMD2<Float>, width, depth: Int, now: UnsafeMutablePointer<SIMD4<Float>>, open: UnsafeMutablePointer<Float>
        /// Blended over the open cells about `p`, with the slopes of fear and scent.
        @inline(__always) func here(_ p: SIMD2<Float>) -> SIMD4<Float> {
            let q = simd_int(simd_clamp((p - low) * (1 / MoodField.cell), .zero, SIMD2(Float(width) - 1, Float(depth) - 1)))
            return now[Int(q.y) &* width &+ Int(q.x)]
        }
        @inline(__always) func at(_ p: SIMD2<Float>) -> (value: SIMD4<Float>, dx: SIMD4<Float>, dy: SIMD4<Float>) {
            let q = simd_clamp((p - low) * (1 / MoodField.cell) - 0.5, .zero, SIMD2(Float(width) - 1.01, Float(depth) - 1.01))
            let whole = simd_int(q), x = Int(whole.x), y = Int(whole.y), f = q - simd_float(whole), i = y * width + x
            // A walled-up cell says nothing: it repeats its open neighbour, so a wall does not look like safety.
            var a = now[i], b = now[i + 1], c = now[i + width], d = now[i + width + 1]
            let oa = open[i] > 0, ob = open[i + 1] > 0, oc = open[i + width] > 0, od = open[i + width + 1] > 0
            if !(oa && ob && oc && od) {
                let a0 = a, b0 = b, c0 = c, d0 = d
                if !oa { a = ob ? b0 : (oc ? c0 : d0) }
                if !ob { b = oa ? a0 : (od ? d0 : c0) }
                if !oc { c = od ? d0 : (oa ? a0 : b0) }
                if !od { d = oc ? c0 : (ob ? b0 : a0) }
            }
            let top = a + (b - a) * f.x, bottom = c + (d - c) * f.x
            return (top + (bottom - top) * f.y, (b - a) * (1 - f.y) + (d - c) * f.y, bottom - top)
        }
    }
}

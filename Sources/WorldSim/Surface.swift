import Foundation
import simd
import VoxelEngine

/// What a size class can do. Lengths are world units.
public struct BodyRule: Sendable, Equatable {
    /// `step` is the largest rise from one cell to the next, `over` the height of things it stands above without touching them.
    public var radius, height, step, over, wade: Float
    public init(radius: Float, height: Float, step: Float, over: Float, wade: Float) {
        (self.radius, self.height, self.step, self.over, self.wade) = (radius, height, step, over, wade) }
    public static let person = BodyRule(radius: 0.28, height: 0.67, step: 0.3, over: 0.3, wade: 0.35)
    public static let vehicle = BodyRule(radius: 0.6, height: 1.4, step: 0.25, over: 0.25, wade: 0.15)
    /// Hip-to-boot width, not the reach of the arms.
    public static let giant = BodyRule(radius: 2.2, height: 12, step: 1.25, over: 1.5, wade: 9)
}

/// The eight ways out of a cell, counter-clockwise from +x. Even ones are straight, odd ones diagonal; `d ^ 4` is the way back.
enum Way {
    static let none: UInt8 = 0, arrived: UInt8 = 9
    static let straight: Int32 = 5, diagonal: Int32 = 7, wet: Int32 = 5
    // One hexadecimal digit for each way: the step plus one.
    @inline(__always) static func dx(_ d: Int) -> Int { Int((0x2100_0122 as UInt32) >> UInt32(d * 4) & 15) - 1 }
    @inline(__always) static func dy(_ d: Int) -> Int { Int((0x0001_2221 as UInt32) >> UInt32(d * 4) & 15) - 1 }
    @inline(__always) static func cost(_ d: Int) -> Int32 { d & 1 == 0 ? straight : diagonal }
}

/// The walkable world: tiles of 16 x 16 cells, up to four floors in a column, lowest first.
///
/// A node is `sheet * 256 + cell`; a sheet holds one floor rank of one tile. All buffers are reserved once and touched on use,
/// so an unused floor costs address space, not memory.
public final class Surface {
    public static let cell: Float = 0.5
    static let side = 16, floors = 4, scale: Float = 64
    static let nothing = Int16.min
    /// How much lower or higher the ground may be where a person stands off the middle of the cell.
    static let level: Float = 0.15
    /// Two of these stay inside the cell.
    static let shiftStep: Float = 0.115

    public let low: SIMD3<Float>, high: SIMD3<Float>
    let columns, rows, tiles, width, depth, capacity: Int
    public private(set) var sheets = 0
    /// Floors above the fourth in a column. Never silent: a city that needs more must say so.
    public private(set) var droppedFloors = 0
    public private(set) var revision: UInt64 = 0
    let rules: UnsafeMutablePointer<BodyRule>
    /// How far from a floor a body of each class still belongs to it, in 1/64 unit.
    private let rises: SIMD4<Int32>

    /// tile * 4 + rank -> sheet or -1, and back.
    let directory, sheetTile: UnsafeMutablePointer<Int32>, sheetRank: UnsafeMutablePointer<UInt8>
    /// Floor and ceiling in 1/64 unit, water over the floor in 1/16 unit.
    let floor, roof: UnsafeMutablePointer<Int16>, water: UnsafeMutablePointer<UInt8>
    /// Bits 0-2: a body of that class fits. Bits 3-4: person, vehicle have room all round. Bit 5: the ground is even across the cell.
    /// Bits 6-7: person, vehicle have room, every way is open and all neighbours lie on this sheet, so where exactly one stands is no matter.
    let fit: UnsafeMutablePointer<UInt8>
    /// Where in the cell a person stands, in `shiftStep` from the middle, 4 bits each.
    let anchor: UnsafeMutablePointer<UInt8>
    /// Per class, one bit for each way that is open.
    let open: UnsafeMutablePointer<UInt8>
    /// Floor rank across each way, 2 bits each: for people and vehicles, then for giants.
    let near: UnsafeMutablePointer<UInt16>
    private let touched: UnsafeMutablePointer<UInt8>

    /// Nodes whose ways changed in the last update, by class. Consumers read them before the next one.
    /// `Surface.moved` is set where the floor or a neighbour is another one than before, not merely a way open or shut.
    static let moved: Int32 = 1 << 30
    private(set) var changed: [[Int32]] = [[], [], []]
    /// Tiles whose columns were sampled again in the last update.
    public private(set) var rebuiltTiles = 0, sampledCells = 0

    private enum Phase: Int { case sample, fitSmall, straightSmall, diagonalSmall, reportSmall, fitGiant, straightGiant, diagonalGiant, reportGiant }
    private static let phases = 9
    private let rects: UnsafeMutablePointer<SIMD4<UInt8>>
    private var marked: [[Int32]] = Array(repeating: [], count: phases)
    /// Where the work stands: phase, tile in its list, row in that tile. And how many questions the solids and the columns were asked.
    private var phase = 0, item = 0, line = 0, asked = 0
    /// A second surface, in use only around the regions being taken in. It gets there over many steps while everybody goes on
    /// reading the old state here; ways, floors and regions that do not fit together must never be seen.
    private lazy var draft = Surface(draftOf: self)
    private var drafted: [Int32] = []; private(set) var isDrafting = false
    /// A question to the solids costs about as much as this many visited cells of a field: 0.83 to 0.08 µs in the real city.
    static let question = 10

    /// How far down each tile is searched for floors: `low.z`, and less near `deep` points.
    private let bottom: UnsafeMutablePointer<Float>

    /// `deep`: places known to lie below `low.z`, such as sunken islands. Only the tiles about them are searched that far.
    public init(low: SIMD3<Float>, high: SIMD3<Float>, rules: [BodyRule] = [.person, .vehicle, .giant], deep: [SIMD3<Float>] = []) {
        precondition(rules.count == 3 && high.x > low.x && high.y > low.y && high.z > low.z && max(abs(low.z), abs(high.z)) < 500)
        (self.low, self.high) = (low, high)
        let unit = Self.cell * Float(Self.side)
        columns = Int(((high.x - low.x) / unit).rounded(.up)); rows = Int(((high.y - low.y) / unit).rounded(.up))
        tiles = columns * rows; width = columns * Self.side; depth = rows * Self.side; capacity = tiles * Self.floors
        let n = capacity * 256
        self.rules = .allocate(capacity: 3); self.rules.initialize(from: rules, count: 3)
        rises = SIMD4(Int32(rules[0].step * Self.scale) + 4, Int32(rules[1].step * Self.scale) + 4, Int32(rules[2].step * Self.scale) + 4, 0)
        directory = Self.reserve(tiles * Self.floors); sheetTile = Self.reserve(capacity); sheetRank = Self.reserve(capacity)
        floor = Self.reserve(n); roof = Self.reserve(n); water = Self.reserve(n); fit = Self.reserve(n); anchor = Self.reserve(n)
        open = Self.reserve(n * 3); near = Self.reserve(n * 2); touched = Self.reserve(n)
        rects = Self.reserve(tiles * Self.phases)
        touchedTile = Self.reserve(tiles)
        bottom = .allocate(capacity: tiles); bottom.initialize(repeating: low.z, count: tiles)
        for i in 0..<tiles * Self.floors { directory[i] = -1 }
        for i in 0..<tiles * Self.phases { rects[i] = [255, 255, 0, 0] }
        for t in 0..<tiles {
            let mid = SIMD2(low.x, low.y) + (SIMD2(Float(t % columns), Float(t / columns)) + 0.5) * unit
            for p in deep where simd_distance(mid, SIMD2(p.x, p.y)) < 24 { bottom[t] = min(bottom[t], p.z - 4) }
        }
        for t in 0..<tiles { _ = sheet(t, 0) }
    }

    private init(draftOf s: Surface) {
        (low, high, columns, rows, tiles, width, depth, capacity, rises) = (s.low, s.high, s.columns, s.rows, s.tiles, s.width, s.depth, s.capacity, s.rises)
        let n = capacity * 256
        rules = .allocate(capacity: 3); rules.initialize(from: s.rules, count: 3)
        directory = Self.reserve(tiles * Self.floors); sheetTile = Self.reserve(capacity); sheetRank = Self.reserve(capacity)
        floor = Self.reserve(n); roof = Self.reserve(n); water = Self.reserve(n); fit = Self.reserve(n); anchor = Self.reserve(n)
        open = Self.reserve(n * 3); near = Self.reserve(n * 2); touched = Self.reserve(n)
        rects = Self.reserve(tiles * Self.phases); for i in 0..<tiles * Self.phases { rects[i] = [255, 255, 0, 0] }
        touchedTile = Self.reserve(1); bottom = .allocate(capacity: tiles); bottom.initialize(from: s.bottom, count: tiles)
        for p in marked.indices { marked[p].reserveCapacity(tiles) }
    }

    deinit {
        bottom.deallocate(); rules.deallocate(); directory.deallocate(); sheetTile.deallocate(); sheetRank.deallocate(); floor.deallocate(); roof.deallocate()
        water.deallocate(); fit.deallocate(); anchor.deallocate(); open.deallocate(); near.deallocate(); touched.deallocate(); rects.deallocate(); touchedTile.deallocate()
    }

    /// Zeroed memory the system hands over page by page as it is touched.
    static func reserve<T>(_ count: Int) -> UnsafeMutablePointer<T> {
        let raw = calloc(max(1, count), MemoryLayout<T>.stride)!
        return raw.bindMemory(to: T.self, capacity: max(1, count))
    }

    /// Bytes in use by sheets that exist.
    public var bytes: Int { (sheets + draftTiles * sheets / tiles) * 256 * (2 + 2 + 1 + 1 + 1 + 3 + 4 + 1) + tiles * (Self.floors * 4 + Self.phases * 4) }
    var nodes: Int { sheets * 256 }

    // MARK: Nodes

    private func sheet(_ tile: Int, _ rank: Int) -> Int {
        let at = tile * Self.floors + rank
        if directory[at] >= 0 { return Int(directory[at]) }
        let s = sheets; sheets += 1
        directory[at] = Int32(s); sheetTile[s] = Int32(tile); sheetRank[s] = UInt8(rank)
        for i in s * 256..<(s + 1) * 256 { floor[i] = Self.nothing; roof[i] = Self.nothing }
        return s
    }

    /// Node of a column's floor, or -1.
    @inline(__always) func node(_ x: Int, _ y: Int, rank: Int) -> Int {
        guard x >= 0, y >= 0, x < width, y < depth else { return -1 }
        let s = directory[((y >> 4) * columns + (x >> 4)) * Self.floors + rank]
        guard s >= 0 else { return -1 }
        let n = Int(s) << 8 | (y & 15) << 4 | (x & 15)
        return floor[n] == Self.nothing ? -1 : n
    }

    @inline(__always) func column(_ n: Int) -> (x: Int, y: Int) {
        let t = Int(sheetTile[n >> 8]), row = t / columns
        return ((t - row * columns) << 4 | n & 15, row << 4 | (n >> 4) & 15)
    }

    /// What it takes to step from node to node, for loops that keep it in registers.
    struct Steps {
        let directory, sheetTile: UnsafeMutablePointer<Int32>, sheetRank: UnsafeMutablePointer<UInt8>, near: UnsafeMutablePointer<UInt16>
        let columns: Int, group: Int

        @inline(__always) func across(_ n: Int, _ d: Int) -> Int {
            plain(n) ? n + Way.dx(d) + Way.dy(d) << 4 : around(n, d) }
        /// All neighbours lie on the same sheet, as for most cells of a street.
        @inline(__always) func plain(_ n: Int) -> Bool {
            (n + 1) & 14 != 0 && (n >> 4 + 1) & 14 != 0 && near[n << 1 | group] == UInt16(sheetRank[n >> 8]) * 0x5555 }
        @inline(__always) func around(_ n: Int, _ d: Int) -> Int {
            let s = n >> 8, x = (n & 15) + Way.dx(d), y = ((n >> 4) & 15) + Way.dy(d)
            let rank = Int(near[n << 1 | group] >> UInt16(d * 2)) & 3
            if (x | y) & ~15 == 0, rank == Int(sheetRank[s]) { return s << 8 | y << 4 | x }
            let t = Int(sheetTile[s]) + (x >> 4) + (y >> 4) * columns
            return Int(directory[t * Surface.floors + rank]) << 8 | (y & 15) << 4 | (x & 15)
        }
    }
    @inline(__always) func steps(giant: Bool) -> Steps {
        Steps(directory: directory, sheetTile: sheetTile, sheetRank: sheetRank, near: near, columns: columns, group: giant ? 1 : 0) }
    /// The node across way `d`. Only asked of ways that are open or being judged.
    @inline(__always) func across(_ n: Int, _ d: Int, giant: Bool) -> Int { steps(giant: giant).across(n, d) }

    /// Where a body of this class stands in the cell.
    @inline(__always) func spot(_ n: Int, person: Bool) -> SIMD2<Float> {
        let (x, y) = column(n)
        let middle = SIMD2(low.x, low.y) + (SIMD2(Float(x), Float(y)) + 0.5) * Self.cell
        guard person, anchor[n] != 0 else { return middle }
        return middle + Self.shift(anchor[n])
    }
    public func position(of n: Int, size: SizeClass) -> SIMD3<Float> {
        let p = spot(n, person: size == .person); return [p.x, p.y, Float(floor[n]) / Self.scale] }

    @inline(__always) private static func shift(_ a: UInt8) -> SIMD2<Float> {
        a == 0 ? .zero : SIMD2(Float(Int(a & 15) - 8), Float(Int(a >> 4) - 8)) * shiftStep }

    @inline(__always) func fits(_ n: Int, _ size: SizeClass) -> Bool { fit[n] >> size.rawValue & 1 != 0 }

    /// The floor of `p`'s own column where the class fits, nearest in height and at most a step away; or -1.
    @inline(__always) func own(_ p: SIMD3<Float>, _ size: SizeClass) -> Int {
        let q = (SIMD2(p.x, p.y) - SIMD2(low.x, low.y)) * (1 / Self.cell)
        guard q.x >= 0, q.y >= 0, q.x < Float(width), q.y < Float(depth) else { return -1 }
        let x = Int(q.x), y = Int(q.y), at = ((y >> 4) * columns + (x >> 4)) * Self.floors, cell = (y & 15) << 4 | (x & 15)
        let z = Int32(max(-500, min(500, p.z)) * Self.scale)
        var best = -1, gap = rises[Int(size.rawValue)]
        for r in 0..<Self.floors {
            let s = directory[at + r]; if s < 0 { break }
            let n = Int(s) << 8 | cell, f = floor[n]
            if f == Self.nothing { break }
            let g = abs(Int32(f) &- z)
            if g < gap, fits(n, size) { gap = g; best = n }
        }
        return best
    }

    /// The node a body at `p` belongs to: its own cell, else the closest one within `reach` cells where it fits.
    /// A cell whose floor is more than a step above or below is another place, such as the top of the crate one stands beside.
    @inline(__always) func stand(_ p: SIMD3<Float>, _ size: SizeClass) -> Int {
        let n = own(p, size)
        return n >= 0 ? n : stand(near: p, size, reach: size == .giant ? 6 : 2, rise: size == .giant ? 6 : 1)
    }

    func stand(near p: SIMD3<Float>, _ size: SizeClass, reach: Int, rise: Float) -> Int {
        guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return -1 }
        let q = simd_clamp((SIMD2(p.x, p.y) - SIMD2(low.x, low.y)) / Self.cell, SIMD2(repeating: -1000), SIMD2(repeating: 1e6))
        let cx = Int(q.x.rounded(.down)), cy = Int(q.y.rounded(.down))
        var best = -1, score = Float.infinity
        for ring in 0...reach {
            // A nearer ring always wins once the next one cannot hold anything closer.
            if best >= 0, Float(ring - 1) * Self.cell > score.squareRoot() { break }
            for y in cy - ring...cy + ring {
                let edge = y == cy - ring || y == cy + ring
                for x in stride(from: cx - ring, through: cx + ring, by: edge || ring == 0 ? 1 : 2 * ring) {
                    for r in 0..<Self.floors {
                        let n = node(x, y, rank: r); if n < 0 { break }
                        guard fits(n, size) else { continue }
                        let dz = Float(floor[n]) / Self.scale - p.z
                        guard abs(dz) <= rise else { continue }
                        let d = spot(n, person: size == .person) - SIMD2(p.x, p.y)
                        // Beyond a step up or down only a body in the air or off its floor belongs there.
                        let far = max(0, abs(dz) - rules[Int(size.rawValue)].step), s = simd_length_squared(d) + 16 * far * far
                        if s < score { score = s; best = n }
                    }
                }
            }
        }
        return best
    }

    // MARK: Building

    /// How often everything was sampled anew. Whoever keeps something derived from the surface starts over when it rises.
    private(set) var rebuilds = 0

    public func rebuildAll(_ solids: any Solids) {
        rebuilds += 1
        for t in 0..<tiles { mark(.sample, tile: t) }
        revision = solids.revision; isDrafting = false
        begin(); _ = run(solids)
    }

    func save(_ w: inout SurveyWriter) {
        for v in [columns, rows, sheets, droppedFloors] { w.put(v) }
        w.put(directory, tiles * Self.floors); w.put(sheetTile, sheets); w.put(sheetRank, sheets)
        w.put(floor, nodes); w.put(roof, nodes); w.put(water, nodes); w.put(fit, nodes); w.put(anchor, nodes); w.put(open, nodes * 3); w.put(near, nodes * 2)
    }
    /// False leaves a surface nobody may use.
    func load(_ r: inout SurveyReader) -> Bool {
        guard r.get() == columns, r.get() == rows, let count = r.get(), let dropped = r.get(), tiles...capacity ~= count else { return false }
        sheets = count; droppedFloors = dropped
        guard r.get(directory, tiles * Self.floors), r.get(sheetTile, sheets), r.get(sheetRank, sheets), r.get(floor, nodes), r.get(roof, nodes), r.get(water, nodes),
              r.get(fit, nodes), r.get(anchor, nodes), r.get(open, nodes * 3), r.get(near, nodes * 2) else { return false }
        // Every sheet belongs where the directory says, and the other way round.
        for i in 0..<tiles * Self.floors where directory[i] != -1 { let s = Int(directory[i]); guard s >= 0, s < sheets, Int(sheetTile[s]) * Self.floors + Int(sheetRank[s]) == i else { return false } }
        for s in 0..<sheets { guard sheetTile[s] >= 0, Int(sheetTile[s]) < tiles, sheetRank[s] < Self.floors, directory[Int(sheetTile[s]) * Self.floors + Int(sheetRank[s])] == s else { return false } }
        rebuilds += 1; isDrafting = false
        return true
    }
    /// Sample `regions` again, where the solids are not as they were when this surface was saved.
    func resume(_ solids: any Solids, _ regions: [(low: SIMD3<Float>, high: SIMD3<Float>)]) {
        waiting = regions; revision = solids.revision
        while !waiting.isEmpty { update(solids, limit: 64) }
    }

    /// Edits seen but not taken in yet, oldest first.
    private var waiting: [(low: SIMD3<Float>, high: SIMD3<Float>)] = []
    var hasWaiting: Bool { !waiting.isEmpty || isDrafting }
    func isBehind(_ solids: any Solids) -> Bool { solids.revision != revision || hasWaiting }

    /// Take in the edits since the last call, at most `limit` of them. Returns false when nothing changed.
    @discardableResult public func update(_ solids: any Solids, limit most: Int = .max) -> Bool {
        precondition(!isDrafting, "one or the other way")
        guard hear(solids, most, in: self) else { return false }
        begin(); _ = run(solids)
        return true
    }

    /// The same, a piece at a time: at most about `work` visited cells' worth, more only to finish a row of a tile. Nothing here
    /// changes until all of it is done; then `done` is true and `changed` tells what is new.
    func takeIn(_ solids: any Solids, limit most: Int, work: Int) -> (done: Bool, used: Int) {
        if !isDrafting {
            guard hear(solids, most, in: draft) else { return (true, 0) }
            // Everything a phase reads or writes lies this close to a sampled cell.
            let reach = (2 * Int((rules[2].radius / Self.cell).rounded(.up)) + 8 + 15) / 16
            draft.adopt(self); drafted.reserveCapacity(tiles)
            for t in draft.marked[0] { let x = Int(t) % columns, y = Int(t) / columns
                for j in max(0, y - reach)...min(rows - 1, y + reach) { for i in max(0, x - reach)...min(columns - 1, x + reach) {
                    let k = j * columns + i; if touchedTile[k] & 1 == 0 { touchedTile[k] |= 1; drafted.append(Int32(k)) } } } }
            for t in drafted { draft.copy(tile: Int(t), from: self); if touchedTile[Int(t)] & 2 == 0 { touchedTile[Int(t)] = 3; draftTiles += 1 } }
            draft.begin(); isDrafting = true
            (rebuiltTiles, sampledCells) = (draft.rebuiltTiles, draft.sampledCells)
        }
        let before = draft.asked, done = draft.run(solids, budget: max(0, work) / Self.question + 1)
        if done {
            adopt(draft); for t in drafted { copy(tile: Int(t), from: draft); touchedTile[Int(t)] = 2 }
            drafted.removeAll(keepingCapacity: true); swap(&changed, &draft.changed); isDrafting = false
        }
        return (done, (draft.asked - before) * Self.question)
    }
    /// Bit 0: in the draft now, bit 1: has been before, so its memory is in use.
    private let touchedTile: UnsafeMutablePointer<UInt8>
    private var draftTiles = 0

    private func adopt(_ s: Surface) {
        sheets = s.sheets; droppedFloors = s.droppedFloors
        memcpy(directory, s.directory, tiles * Self.floors * 4); memcpy(sheetTile, s.sheetTile, sheets * 4); memcpy(sheetRank, s.sheetRank, sheets)
    }
    private func copy(tile: Int, from o: Surface) {
        for r in 0..<Self.floors { let s = Int(directory[tile * Self.floors + r]); if s < 0 { break }
            func take<T>(_ to: UnsafeMutablePointer<T>, _ from: UnsafeMutablePointer<T>, _ each: Int = 1) { let n = 256 * each; memcpy(to + s * n, from + s * n, n * MemoryLayout<T>.stride) }
            take(floor, o.floor); take(roof, o.roof); take(water, o.water); take(fit, o.fit); take(anchor, o.anchor); take(open, o.open, 3); take(near, o.near, 2); take(touched, o.touched) }
    }

    /// Mark on `s` what the solids say has changed. False when there is nothing.
    private func hear(_ solids: any Solids, _ most: Int, in s: Surface) -> Bool {
        if solids.revision != revision { waiting += solids.dirty(since: revision); revision = solids.revision }
        guard !waiting.isEmpty else { for c in 0..<3 { changed[c].removeAll(keepingCapacity: true) }; return false }
        let limit = SIMD2(Float(width), Float(depth))
        for r in waiting.prefix(most) {
            // One cell more on each side: an edit on a cell's rim may round into its neighbour.
            let a = simd_clamp((SIMD2(r.low.x, r.low.y) - SIMD2(low.x, low.y)) / Self.cell - 1, .zero - 2, limit + 2)
            let b = simd_clamp((SIMD2(r.high.x, r.high.y) - SIMD2(low.x, low.y)) / Self.cell + 1, .zero - 2, limit + 2)
            s.mark(.sample, Int(a.x.rounded(.down)), Int(a.y.rounded(.down)), Int(b.x.rounded(.down)), Int(b.y.rounded(.down)))
        }
        waiting.removeFirst(min(waiting.count, most))
        return true
    }

    private func mark(_ phase: Phase, tile: Int) {
        let x = (tile % columns) << 4, y = (tile / columns) << 4; mark(phase, x, y, x + 15, y + 15) }

    private func mark(_ phase: Phase, _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
        let x0 = max(0, x0), y0 = max(0, y0), x1 = min(width - 1, x1), y1 = min(depth - 1, y1)
        guard x0 <= x1, y0 <= y1 else { return }
        for ty in y0 >> 4...y1 >> 4 { for tx in x0 >> 4...x1 >> 4 {
            let t = ty * columns + tx, at = phase.rawValue * tiles + t
            var r = rects[at]
            if r.x == 255 { marked[phase.rawValue].append(Int32(t)) }
            r.x = min(r.x, UInt8(max(x0 - tx << 4, 0))); r.y = min(r.y, UInt8(max(y0 - ty << 4, 0)))
            r.z = max(r.z, UInt8(min(x1 - tx << 4, 15))); r.w = max(r.w, UInt8(min(y1 - ty << 4, 15)))
            rects[at] = r
        } }
    }

    /// Visit the marked cells tile by tile and carry the mark, grown, into the next phase. False when `end` questions came first.
    private func each(_ now: Phase, then next: Phase?, grow: Int, until end: Int, _ body: (Int, Int, Int) -> Void) -> Bool {
        guard phase == now.rawValue else { return true }
        while item < marked[phase].count {
            let t = Int(marked[phase][item]), at = phase * tiles + t, r = rects[at], ox = (t % columns) << 4, oy = (t / columns) << 4
            line = max(line, Int(r.y))
            while line <= Int(r.w) {
                if asked >= end { return false }
                for x in Int(r.x)...Int(r.z) { asked += 1; body(t, ox + x, oy + line) }
                line += 1
            }
            rects[at] = [255, 255, 0, 0]; line = 0; item += 1
            if let next { mark(next, ox + Int(r.x) - grow, oy + Int(r.y) - grow, ox + Int(r.z) + grow, oy + Int(r.w) + grow) }
        }
        marked[phase].removeAll(keepingCapacity: true); item = 0; phase += 1
        return true
    }

    private func begin() {
        phase = 0; item = 0; line = 0; asked = 0
        for c in 0..<3 { changed[c].removeAll(keepingCapacity: true) }
        rebuiltTiles = marked[0].count; sampledCells = 0
        let large = Int((rules[2].radius / Self.cell).rounded(.up))
        // The giants' first phase grows from the same samples.
        for i in 0..<marked[0].count {
            let t = Int(marked[0][i]), r = rects[t], ox = (t % columns) << 4, oy = (t / columns) << 4
            sampledCells += (Int(r.z) - Int(r.x) + 1) * (Int(r.w) - Int(r.y) + 1)
            mark(.fitGiant, ox + Int(r.x) - large, oy + Int(r.y) - large, ox + Int(r.z) + large, oy + Int(r.w) + large)
        }
    }
    /// False when `budget` questions were not enough; call it again. The phases go in the order of their numbers.
    private func run(_ solids: any Solids, budget: Int = .max) -> Bool {
        let small = Int((max(rules[0].radius, rules[1].radius) / Self.cell + 1).rounded(.up)), end = budget == .max ? .max : asked + budget
        return each(.sample, then: .fitSmall, grow: small, until: end) { t, x, y in sample(solids, t, x, y) }
            && each(.fitSmall, then: .straightSmall, grow: 1, until: end) { _, x, y in measure(solids, x, y) }
            && each(.straightSmall, then: .diagonalSmall, grow: 1, until: end) { _, x, y in link(solids, x, y, giant: false) }
            && each(.diagonalSmall, then: .reportSmall, grow: 1, until: end) { _, x, y in corner(solids, x, y, giant: false) }
            && each(.reportSmall, then: nil, grow: 0, until: end) { _, x, y in report(x, y, 0..<2) }
            && each(.fitGiant, then: .straightGiant, grow: 1, until: end) { _, x, y in measureGiant(x, y) }
            && each(.straightGiant, then: .diagonalGiant, grow: 1, until: end) { _, x, y in link(solids, x, y, giant: true) }
            && each(.diagonalGiant, then: .reportGiant, grow: 1, until: end) { _, x, y in corner(solids, x, y, giant: true) }
            && each(.reportGiant, then: nil, grow: 0, until: end) { _, x, y in report(x, y, 2..<3) }
    }

    private func middle(_ x: Int, _ y: Int) -> SIMD2<Float> { SIMD2(low.x, low.y) + (SIMD2(Float(x), Float(y)) + 0.5) * Self.cell }

    /// Find the floors of one column from the sky down.
    private func sample(_ solids: any Solids, _ tile: Int, _ x: Int, _ y: Int) {
        let p = middle(x, y), deepest = bottom[tile], least: Float = 0.5
        var found = (SIMD8<Float>(repeating: 0), SIMD8<Float>(repeating: 0)), count = 0
        var from = high.z, ceiling = Float(500)
        while count < 8 {
            asked += 3
            let z = solids.support([p.x, p.y, from]).z
            guard z > deepest else { break }
            if ceiling - z >= least { found.0[count] = z; found.1[count] = ceiling; count += 1 }
            var q = z - least / 2
            while q > deepest, solids.isSolid([p.x, p.y, q]) { q -= least }
            guard q > deepest else { break }
            ceiling = solids.trace(from: [p.x, p.y, q], to: [p.x, p.y, z])?.point.z ?? z
            from = q
        }
        if count > Self.floors { droppedFloors += count - Self.floors }
        let level = solids.water(at: p)
        for r in 0..<Self.floors {
            let i = count - 1 - r
            if i < 0 {
                let s = directory[tile * Self.floors + r]; if s < 0 { break }
                let n = Int(s) << 8 | (y & 15) << 4 | (x & 15)
                if floor[n] != Self.nothing { floor[n] = Self.nothing; roof[n] = Self.nothing; water[n] = 0; touched[n] = 0x77 }
                continue
            }
            let n = sheet(tile, r) << 8 | (y & 15) << 4 | (x & 15)
            let f = Int16((found.0[i] * Self.scale).rounded()), c = Int16(min(32000, (found.1[i] * Self.scale).rounded(.down)))
            let wet = UInt8(max(0, min(255, (((level ?? -500) - found.0[i]) * 16).rounded(.up))))
            if floor[n] == Self.nothing || abs(Int32(floor[n]) - Int32(f)) > 16 || (wet == 0) != (water[n] == 0) { touched[n] = 0x77 }
            floor[n] = f; roof[n] = c; water[n] = wet
        }
    }

    @inline(__always) private func clear(_ solids: any Solids, _ p: SIMD2<Float>, _ z: Float, _ r: Float, _ rule: BodyRule) -> Bool {
        asked += 1; return solids.press(on: [p.x, p.y, z + rule.over], radius: r, height: max(0.1, rule.height - rule.over)) == nil }

    /// Height of the ground at `p` if one step reaches it from both heights.
    @inline(__always) private func level(_ solids: any Solids, _ p: SIMD2<Float>, _ a: Float, _ b: Float, _ step: Float) -> Float? {
        asked += 1; let z = solids.support([p.x, p.y, max(a, b) + 0.3]).z
        return z >= max(a, b) - step - 0.02 && z <= min(a, b) + step + 0.02 ? z : nil
    }

    /// People and vehicles ask the solids whether they fit. People may stand off the middle of a cell, so a narrow door is found
    /// wherever it lies on the lattice.
    private func measure(_ solids: any Solids, _ x: Int, _ y: Int) {
        let p = middle(x, y)
        for r in 0..<Self.floors {
            let n = node(x, y, rank: r); if n < 0 { emptied(x, y, r, bits: 0b1111_1011); continue }
            let z = Float(floor[n]) / Self.scale, room = Float(roof[n]) / Self.scale - z, wet = Float(water[n]) / 16
            var bits: UInt8 = 0, at: UInt8 = 0
            if [SIMD2<Float>(-0.2, -0.2), [0.2, -0.2], [-0.2, 0.2], [0.2, 0.2]].allSatisfy({ level(solids, p + $0, z, z, rules[1].step) != nil }) { bits = 32 }
            for c in 0..<2 {
                let rule = rules[c]
                guard room >= rule.height, wet <= rule.wade else { continue }
                if clear(solids, p, z, rule.radius + 0.36, rule) { bits |= (bits & 32 != 0 ? 9 : 1) << UInt8(c); continue }
                if clear(solids, p, z, rule.radius, rule) { bits |= 1 << UInt8(c); continue }
                guard c == 0 else { continue }
                for k in 0..<24 {
                    let a = Self.tries[k], q = p + Self.shift(a)
                    if clear(solids, q, z, rule.radius, rule), abs(solids.support([q.x, q.y, z + rule.over]).z - z) <= Self.level { bits |= 1; at = a; break }
                }
            }
            if (bits ^ fit[n]) & 3 != 0 { touched[n] |= 3 }
            fit[n] = fit[n] & 4 | bits; anchor[n] = at
        }
    }

    /// Other places to stand in a cell, nearest to the middle first.
    private static let tries: [UInt8] = {
        var all: [(Int, UInt8)] = []
        for j in -2...2 { for i in -2...2 where i != 0 || j != 0 { all.append((i * i + j * j, UInt8(i + 8) | UInt8(j + 8) << 4)) } }
        return all.sorted { $0 < $1 }.map(\.1)
    }()

    private func emptied(_ x: Int, _ y: Int, _ r: Int, bits: UInt8) {
        let s = directory[((y >> 4) * columns + (x >> 4)) * Self.floors + r]; guard s >= 0 else { return }
        let n = Int(s) << 8 | (y & 15) << 4 | (x & 15)
        fit[n] &= ~bits; if bits & 1 != 0 { anchor[n] = 0 }
    }

    /// Giants read the columns under both boots: low things are stepped over, anything between that and the head stops them.
    private func measureGiant(_ x: Int, _ y: Int) {
        let rule = rules[2], reach = Int((rule.radius / Self.cell).rounded(.up)), limit = rule.radius * rule.radius / (Self.cell * Self.cell)
        for r in 0..<Self.floors {
            let n = node(x, y, rank: r); if n < 0 { emptied(x, y, r, bits: 4); continue }
            let f = Int32(floor[n]), top = f + Int32(rule.height * Self.scale), over = f + Int32(rule.over * Self.scale)
            var ok = Int32(roof[n]) >= top && Float(water[n]) / 16 <= rule.wade
            if ok { scan: for j in -reach...reach { for i in -reach...reach where Float(i * i + j * j) <= limit {
                var free = false
                for k in 0..<Self.floors {
                    let m = node(x + i, y + j, rank: k); if m < 0 { break }
                    if Int32(floor[m]) <= over, Int32(roof[m]) >= top { free = true; break }
                }
                if !free { ok = false; break scan }
            } } }
            if ok != (fit[n] & 4 != 0) { touched[n] |= 4 }
            fit[n] = fit[n] & ~4 | (ok ? 4 : 0)
        }
    }

    /// The floor in the next column a body here would step on, or -1. Only floors a giant can stand up on count for giants.
    private func facing(_ n: Int, _ x: Int, _ y: Int, giant: Bool) -> Int {
        let f = Int32(floor[n]), tall = Int32(rules[2].height * Self.scale)
        var best = -1, gap = Int32.max
        for r in 0..<Self.floors {
            let m = node(x, y, rank: r); if m < 0 { break }
            if giant, Int32(roof[m]) - Int32(floor[m]) < tall { continue }
            let g = abs(Int32(floor[m]) - f)
            if g < gap { gap = g; best = m }
        }
        return best
    }

    /// Open or shut the straight ways from this column to its neighbours at +x and +y, from both ends at once.
    private func link(_ solids: any Solids, _ x: Int, _ y: Int, giant: Bool) {
        for d in stride(from: 0, to: 4, by: 2) {
            let nx = x + Way.dx(d), ny = y + Way.dy(d)
            guard nx < width, ny < depth else { continue }
            var to = SIMD4<Int32>(repeating: -1), ways = SIMD4<UInt8>.zero
            for r in 0..<Self.floors {
                let n = node(x, y, rank: r); if n < 0 { break }
                let m = facing(n, nx, ny, giant: giant)
                guard m >= 0, facing(m, x, y, giant: giant) == n else { continue }
                to[r] = Int32(m); ways[r] = passable(solids, n, m, giant: giant)
            }
            join(x, y, nx, ny, d, to, ways, giant: giant)
        }
    }

    /// Diagonals towards +y. One is open only when both ways round its corner are, so nobody cuts through a wall's edge.
    private func corner(_ solids: any Solids, _ x: Int, _ y: Int, giant: Bool) {
        let classes = giant ? 2..<3 : 0..<2
        for d in stride(from: 1, to: 4, by: 2) {
            let nx = x + Way.dx(d), ny = y + Way.dy(d), e = d + 1
            guard nx >= 0, nx < width, ny < depth else { continue }
            var to = SIMD4<Int32>(repeating: -1), ways = SIMD4<UInt8>.zero
            for r in 0..<Self.floors {
                let n = node(x, y, rank: r); if n < 0 { break }
                for c in classes {
                    let o = open[n * 3 + c]
                    guard o >> UInt8(d - 1) & 1 != 0, o >> UInt8(e) & 1 != 0 else { continue }
                    let a = across(n, d - 1, giant: giant), b = across(n, e, giant: giant)
                    guard open[a * 3 + c] >> UInt8(e) & 1 != 0, open[b * 3 + c] >> UInt8(d - 1) & 1 != 0 else { continue }
                    let m = across(a, e, giant: giant)
                    guard m == across(b, d - 1, giant: giant) else { continue }
                    to[r] = Int32(m); ways[r] |= 1 << UInt8(c)
                }
                if ways[r] != 0 { ways[r] &= passable(solids, n, Int(to[r]), giant: giant) }
            }
            join(x, y, nx, ny, d, to, ways, giant: giant)
        }
    }

    /// Write one way of every floor in a column, and the same way back, noting what differs from before.
    private func join(_ x: Int, _ y: Int, _ nx: Int, _ ny: Int, _ d: Int, _ to: SIMD4<Int32>, _ ways: SIMD4<UInt8>, giant: Bool) {
        let here = ((y >> 4) * columns + (x >> 4)) * Self.floors, there = ((ny >> 4) * columns + (nx >> 4)) * Self.floors
        let from = (y & 15) << 4 | (x & 15), other = (ny & 15) << 4 | (nx & 15)
        var back = SIMD4<Int32>(repeating: -1), returns = SIMD4<UInt8>.zero
        for r in 0..<Self.floors {
            if to[r] >= 0 { let k = Int(sheetRank[Int(to[r]) >> 8]); back[k] = Int32(r); returns[k] = ways[r] }
            let s = directory[here + r]
            if s >= 0 { set(Int(s) << 8 | from, d, to[r] < 0 ? -1 : Int(sheetRank[Int(to[r]) >> 8]), ways[r], giant: giant) }
        }
        for r in 0..<Self.floors { let s = directory[there + r]; if s >= 0 { set(Int(s) << 8 | other, d ^ 4, Int(back[r]), returns[r], giant: giant) } }
    }

    private func set(_ n: Int, _ d: Int, _ rank: Int, _ ways: UInt8, giant: Bool) {
        let at = n << 1 | (giant ? 1 : 0), bit: UInt8 = 1 << UInt8(d)
        if rank >= 0 {
            let r = near[at] & ~(3 << UInt16(d * 2)) | UInt16(rank) << UInt16(d * 2)
            if r != near[at] { near[at] = r; touched[n] |= giant ? 0x44 : 0x33 }
        }
        for c in giant ? 2..<3 : 0..<2 {
            let was = open[n * 3 + c], now = ways >> UInt8(c) & 1 != 0 ? was | bit : was & ~bit
            if now != was { open[n * 3 + c] = now; touched[n] |= 1 << UInt8(c) }
        }
    }

    /// The classes that can go straight from one standing place to the other: a step they can take, ground under it, nothing in the way.
    private func passable(_ solids: any Solids, _ a: Int, _ b: Int, giant: Bool) -> UInt8 {
        let rise = Float(abs(Int32(floor[a]) - Int32(floor[b]))) / Self.scale, both = fit[a] & fit[b]
        if giant { return both & 4 != 0 && rise <= rules[2].step ? 4 : 0 }
        var ways: UInt8 = 0
        for c in 0..<2 where both >> UInt8(c) & 1 != 0 && rise <= rules[c].step { ways |= 1 << UInt8(c) }
        guard ways != 0 else { return 0 }
        let middle = anchor[a] | anchor[b] == 0
        if ways & 1 != 0, !middle, sweep(solids, a, b, 1, person: true, roomy: 0) == 0 { ways &= ~1 }
        let rest = middle ? ways : ways & 2
        return rest == 0 ? ways : ways & ~rest | sweep(solids, a, b, rest, roomy: floor[a] == floor[b] ? both >> 3 : 0)
    }

    /// Both classes share the ground they are tested on.
    private func sweep(_ solids: any Solids, _ a: Int, _ b: Int, _ asked: UInt8, person: Bool = false, roomy: UInt8) -> UInt8 {
        var ways = asked
        let p = spot(a, person: person), q = spot(b, person: person), za = Float(floor[a]) / Self.scale, zb = Float(floor[b]) / Self.scale
        // Ordered ends, so both sides of a way get the same answer to the last bit.
        let (s, e) = (p.y, p.x) < (q.y, q.x) ? (p, q) : (q, p), top = max(za, zb), bottom = min(za, zb)
        for k in 0..<7 {
            // Halves, quarters, then eighths, so a wall is met early.
            let t = Float(0x7531_624 >> (4 * k) & 15) / 8, at = s + (e - s) * t, z = solids.support([at.x, at.y, top + 0.3]).z
            self.asked += 1
            for c in 0..<2 where ways >> UInt8(c) & 1 != 0 {
                let rule = rules[c]
                // Tested at the height the body will have there: a kerb it clears from above may stop it from below.
                if z < top - rule.step - 0.02 || z > bottom + rule.step + 0.02
                    || !(roomy >> UInt8(c) & 1 != 0 && abs(z - za) < 0.01) && !clear(solids, at, z, rule.radius, rule) { ways &= ~(1 << UInt8(c)) }
            }
            if ways == 0 { return 0 }
        }
        return ways
    }

    private func report(_ x: Int, _ y: Int, _ classes: Range<Int>) {
        let at = ((y >> 4) * columns + (x >> 4)) * Self.floors
        for r in 0..<Self.floors {
            let s = directory[at + r]; if s < 0 { break }
            let n = Int(s) << 8 | (y & 15) << 4 | (x & 15)
            if classes.lowerBound == 0, floor[n] != Self.nothing {
                let same = near[n << 1] == UInt16(r) * 0x5555
                for c in 0..<2 { let bit: UInt8 = 64 << UInt8(c)
                    fit[n] = same && open[n * 3 + c] == 255 && fit[n] >> UInt8(3 + c) & 1 != 0 ? fit[n] | bit : fit[n] & ~bit }
            }
            for c in classes where touched[n] >> UInt8(c) & 1 != 0 {
                changed[c].append(Int32(n) | (touched[n] >> UInt8(4 + c) & 1 != 0 ? Self.moved : 0))
                touched[n] &= ~(0x11 << UInt8(c))
            }
        }
    }

    // MARK: Comparison

    /// First difference in meaning between two surfaces of the same world, or nil. Sheet numbers may differ; nothing else may.
    func difference(from other: Surface) -> String? {
        guard columns == other.columns, rows == other.rows else { return "size" }
        for y in 0..<depth { for x in 0..<width { for r in 0..<Self.floors {
            let a = node(x, y, rank: r), b = other.node(x, y, rank: r)
            if a < 0, b < 0 { break }
            guard a >= 0, b >= 0 else { return "floor \(r) at \(x),\(y)" }
            if floor[a] != other.floor[b] || roof[a] != other.roof[b] || water[a] != other.water[b] { return "height at \(x),\(y),\(r)" }
            if fit[a] != other.fit[b] || anchor[a] != other.anchor[b] { return "fit at \(x),\(y),\(r)" }
            for c in 0..<3 {
                let m = open[a * 3 + c]
                if m != other.open[b * 3 + c] { return "ways of class \(c) at \(x),\(y),\(r)" }
                for d in 0..<8 where m >> UInt8(d) & 1 != 0 {
                    let p = across(a, d, giant: c == 2), q = other.across(b, d, giant: c == 2)
                    if column(p) != other.column(q) || sheetRank[p >> 8] != other.sheetRank[q >> 8] { return "neighbour at \(x),\(y),\(r)" }
                }
            }
        } } }
        return nil
    }
}

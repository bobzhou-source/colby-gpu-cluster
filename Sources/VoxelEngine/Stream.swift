import Foundation
import Metal
import os
import simd

/// One blow, in a model's own voxels. Voxels lower than `floor` have been given back.
struct Cut: Equatable {
    var centre: SIMD3<Float>, half: SIMD3<Float>, turn: SIMD2<Float>?, char: Bool, floor = Int.min
    static let scorch: Float = 2
    init?(_ e: LocalEdit) { switch e {
        case .sphere(let c, let r, let burn): (centre, half, turn, char) = (c, SIMD3(repeating: r), nil, burn)
        case .box(let c, let h, let yaw, let burn): (centre, half, turn, char) = (c, h, SIMD2(cos(yaw), sin(yaw)), burn)
        case .restore: return nil } }
    /// Every voxel whose look this can change, half open: the cut, its scorched skin, and the faces it opens.
    var reach: (low: SIMD3<Int>, high: SIMD3<Int>) { var h = half
        if let t = turn { h.x = abs(t.x) * half.x + abs(t.y) * half.y; h.y = abs(t.y) * half.x + abs(t.x) * half.y }
        h += (char ? Self.scorch : 0) + 1; let a = centre - h, b = centre + h, far: Float = 100_000
        func whole(_ v: Float, _ up: Bool) -> Int { v.isFinite ? Int(min(max(up ? v.rounded(.up) : v.rounded(.down), -far), far)) : 0 }
        return (SIMD3(whole(a.x, false), whole(a.y, false), whole(a.z, false)), SIMD3(whole(b.x, true), whole(b.y, true), whole(b.z, true))) }
    /// The run of x whose voxel centres lie inside, `grow` voxels wider than the cut.
    func row(_ y: Int, _ z: Int, _ grow: Float) -> (Int, Int)? {
        let dy = Float(y) + 0.5 - centre.y, dz = Float(z) + 0.5 - centre.z; var a: Float, b: Float
        if let t = turn { let hx = half.x + grow, hy = half.y + grow; guard abs(dz) <= half.z + grow else { return nil }; (a, b) = (-1e6, 1e6)
            for (slope, rest, h) in [(t.x, t.y * dy, hx), (-t.y, t.x * dy, hy)] {
                if abs(slope) < 1e-5 { if abs(rest) > h { return nil }; continue }
                let p = (-h - rest) / slope, q = (h - rest) / slope; a = max(a, min(p, q)); b = min(b, max(p, q)) }
        } else { let r = half.x + grow, rest = r * r - dy * dy - dz * dz; guard r > 0, rest > 0 else { return nil }; b = rest.squareRoot(); a = -b }
        let x0 = Int((a + centre.x - 0.5).rounded(.up)), x1 = Int((b + centre.x - 0.5).rounded(.down)); return x0 <= x1 ? (x0, x1) : nil }
    /// Take the voxels out of a window whose corner is `o`, and scorch what is left around them. Marks bricks whose paint changed.
    func apply(_ l: inout Level, _ o: SIMD3<Int>, painted: inout [Bool]) {
        let (lo, hi) = reach, size = l.dims &* 8
        let x0 = max(lo.x - o.x, 0), x1 = min(hi.x - o.x, size.x), y0 = max(lo.y - o.y, 0), y1 = min(hi.y - o.y, size.y), z0 = max(max(lo.z, floor) - o.z, 0), z1 = min(hi.z - o.z, size.z)
        guard x0 < x1, y0 < y1, z0 < z1 else { return }
        // Runs of x to clear and to scorch, in window voxels; an empty run ends before it starts.
        let wide = y1 - y0; var runs = [SIMD4<Int32>](repeating: SIMD4(1, 0, 1, 0), count: (z1 - z0) * wide)
        for z in z0..<z1 { for y in y0..<y1 { var r = SIMD4<Int32>(1, 0, 1, 0)
            if let c = row(y + o.y, z + o.z, 0) { r.x = Int32(c.0 - o.x); r.y = Int32(c.1 - o.x) }
            if char, let c = row(y + o.y, z + o.z, Self.scorch) { r.z = Int32(c.0 - o.x); r.w = Int32(c.1 - o.x) }
            runs[(z - z0) * wide + y - y0] = r } }
        // Whole bricks inside the cut simply go; only its skin needs voxels of its own.
        var skin: [(at: Int, brick: SIMD3<Int>)] = []
        for bz in z0 >> 3...(z1 - 1) >> 3 { for by in y0 >> 3...(y1 - 1) >> 3 { for bx in x0 >> 3...(x1 - 1) >> 3 { let i = l.index(bx, by, bz); if l.ref[i] == -1 { continue }
            let low = SIMD3(bx, by, bz) &* 8; var gone = low.z >= z0 && low.z + 8 <= z1 && low.y >= y0 && low.y + 8 <= y1, met = false
            for z in max(low.z, z0)..<min(low.z + 8, z1) { for y in max(low.y, y0)..<min(low.y + 8, y1) { let r = runs[(z - z0) * wide + y - y0]
                if r.x > low.x || r.y < low.x + 7 { gone = false }
                if r.x <= r.y && r.x < low.x + 8 && r.y >= low.x || r.z <= r.w && r.z < low.x + 8 && r.w >= low.x { met = true } } }
            if gone { l.ref[i] = -1 } else if met { skin.append((i, low)) } } } }
        l.cells.reserveCapacity(l.cells.count + skin.count * 512)
        for s in skin { let base = l.materialize(s.at); var burnt = false
            l.cells.withUnsafeMutableBufferPointer { c in
                for z in max(s.brick.z, z0)..<min(s.brick.z + 8, z1) { for y in max(s.brick.y, y0)..<min(s.brick.y + 8, y1) { let r = runs[(z - z0) * wide + y - y0], line = base + ((z & 7) * 8 + (y & 7)) * 8
                    var x = max(Int(r.z) - s.brick.x, 0), end = min(Int(r.w) - s.brick.x, 7)
                    while x <= end { let p = c[line + x]; if p != 0, p >> 24 & 15 != Paint(Material.glass.rawValue) { c[line + x] = Paints.char; burnt = true }; x += 1 }
                    x = max(Int(r.x) - s.brick.x, 0); end = min(Int(r.y) - s.brick.x, 7); while x <= end { c[line + x] = 0; x += 1 } } } }
            if burnt { painted[s.at] = true } } }
}

/// A condition that can also be tried, which NSCondition cannot.
private final class PoolGate: @unchecked Sendable {
    private let mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1), condition = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)
    init() { pthread_mutex_init(mutex, nil); pthread_cond_init(condition, nil) }
    deinit { pthread_cond_destroy(condition); pthread_mutex_destroy(mutex); condition.deallocate(); mutex.deallocate() }
    func lock() { pthread_mutex_lock(mutex) }
    func tryLock() -> Bool { pthread_mutex_trylock(mutex) == 0 }
    func unlock() { pthread_mutex_unlock(mutex) }
    func wait() { pthread_cond_wait(condition, mutex) }
    func broadcast() { pthread_cond_broadcast(condition) }
}
/// Fixed GPU memory for the bricks of every model. Coarse levels stay, fine ones come and go with the view,
/// and a damaged instance owns only the bricks a blow has changed.
final class BrickPool: BrickStore, @unchecked Sendable { // all mutable state is guarded by `gate`
    /// One level of one model in GPU memory. Units whose bricks are identical share it.
    private final class Entry { let runs: [Range<Int>], record, level: Int; let base: Entry?; var stamp: Int, users: [Unit] = [], dependents = 0, leaving = false
        init(_ r: [Range<Int>], _ record: Int, _ level: Int, _ stamp: Int, base: Entry?) { (runs, self.record, self.level, self.stamp, self.base) = (r, record, level, stamp, base) } }
    private enum Source { case building([Slab]), ready(BakedModel) }
    /// What a number stands for: a model as authored, or (with `base`) one instance's damaged copy of it.
    private final class Unit: @unchecked Sendable { let hash: ContentHash, frame: Frame3, base: Unit?; var source: Source
        var entries = [Entry?](repeating: nil, count: 6), loading: UInt8 = 0, broken: UInt8 = 0, refs = 0, idle = false, gaveUp: UInt8 = 0, yielded: UInt8 = 0, hoping: Int?, placed = -1
        var outOfReach: UInt8 { gaveUp | broken }
        func isOut(_ k: Int) -> Bool { (outOfReach | (base?.outOfReach ?? 0)) >> UInt8(k) & 1 != 0 }
        func has(_ k: Int) -> Bool { entries[k] != nil || patches[k].isEmpty && base?.entries[k] != nil }
        var held: [Slab]?, solid: Solid?, askedSolid = false, stale = false
        var cuts: [Cut] = [], patches = [[Int32: Patch]](repeating: [:], count: 6), dirty: (low: SIMD3<Int>, high: SIMD3<Int>)?
        init(_ h: ContentHash, _ f: Frame3, _ s: Source, base: Unit? = nil) { (hash, frame, source, self.base) = (h, f, s, base) } }
    /// Full-detail occupancy on the CPU, for models the simulation asks about while the view keeps them coarse.
    private struct Solid { var grid: [UInt32], masks: [UInt32], used: Int; var bytes: Int { (grid.count + masks.count) * 4 } }

    let models, grid, bricks, attrs, indices: MTLBuffer, limit: Int
    private let gate = PoolGate(), shipped: BakeFile?, cache: URL?, capacity: [Int], coarse = DispatchQueue(label: "voxel.coarse", qos: .userInitiated)
    private var free: [[Range<Int>]] = [], records: [Int] = [], live: [ObjectIdentifier: Entry] = [:]
    private var units: [Int: Unit] = [:], ids: [ModelID: Int] = [:], contents: [ContentHash: Unit] = [:], nextNumber = 0
    /// What every frame asks. A lock of its own, held for a moment only, so that no loader can keep the drawing thread waiting.
    private let posted = OSAllocatedUnfairLock(initialState: (version: 0, full: Float(0), leaving: [Int]()))
    private var changes = 0 { didSet { let n = changes; posted.withLock { $0.version = n } } }
    private var used = 0
    private var taken = [0, 0, 0, 0] { didSet { let f = (0..<4).map { Float(taken[$0]) / Float(capacity[$0]) }.max()!; posted.withLock { $0.full = f } } }
    private var frame = 0, queue: [(Unit, Int)] = [], workers = 0, mostWorkers = 3, writers = 0, owed: [Unit] = [], asleep = false, solidBytes = 0, solidClock = 0
    private var heldBytes = 0, memory = 0, memoryAt = -1
    private var waiting: [Unit] = [], building = 0, missed: [Miss] = [], missedAt: [ContentHash: Int] = [:], finished = 0, told = 0
    /// A model the shipped store lacked. `order` counts finished builds; both stay nil for one that came from the cache of an earlier run.
    struct Miss: Sendable { let name: String, boxes: Int; var milliseconds: Double?, order: Int? }
    var misses: [Miss] { locked { missed } }
    private static let log = Logger(subsystem: "edu.colby.gpu-cluster.community", category: "store")
    private(set) var evicted = 0, refused = 0
    /// Models asked for a level the pool could not hold. The picture is as sharp as it can be until something leaves.
    var stalled: Int { locked { units.values.filter { $0.outOfReach != 0 && !$0.idle }.count } }
    /// This level will not come while things stay as they are: no room, or damaged in the store. One still being built is only late.
    func isBuilding(_ number: Int) -> Bool { locked { guard let u = units[number], case .building = (u.base ?? u).source else { return false }; return true } }
    func hurry(_ on: Bool) { locked { mostWorkers = on ? max(3, ProcessInfo.processInfo.activeProcessorCount - 2) : 3 } }
    nonisolated(unsafe) var waits = true // set before the first frame
    /// How full the fullest buffer is.
    var load: Float { posted.withLock { $0.full } }
    func hasGivenUp(_ number: Int, _ level: Int) -> Bool { locked { isOut(number, level) } }
    func haveGivenUp(_ asked: [(number: Int, level: Int)]) -> [Bool]? { guard enter() else { return nil }; defer { gate.unlock() }; return asked.map { isOut($0.number, $0.level) } }
    private func isOut(_ number: Int, _ level: Int) -> Bool { guard let u = units[number], level >= 0, level < Bricks.levels else { return false }; guard u.isOut(level) else { return false }
        // What comes in its place counts too: until that is there, the picture still gets better.
        return (level + 1..<Bricks.levels).first { !u.isOut($0) }.map(u.has) ?? true }
    private func enter() -> Bool { if waits { gate.lock() } else if !gate.tryLock() { return false }; letGo(); return true }
    private static let recordCount = 16384, solidLimit = 16 << 20

    /// `cache` keeps models built while running; nil keeps them in memory only.
    init?(device: MTLDevice, bake: BakeFile?, cache: URL?, megabytes: Int = 130) {
        limit = megabytes << 20; shipped = bake; self.cache = cache
        capacity = [limit / 100 * 15 / 4, limit / 100 * 43 / 136 - 2, limit / 100 * 12 / 8, limit / 100 * 29 / 2]
        guard let m = device.makeBuffer(length: Self.recordCount * MemoryLayout<ModelRecord>.stride, options: .storageModeShared), let g = device.makeBuffer(length: capacity[0] * 4, options: .storageModeShared),
              let b = device.makeBuffer(length: (capacity[1] + 2) * 136, options: .storageModeShared), let a = device.makeBuffer(length: capacity[2] * 8, options: .storageModeShared), let i = device.makeBuffer(length: capacity[3] * 2, options: .storageModeShared) else { return nil }
        (models, grid, bricks, attrs, indices) = (m, g, b, a, i)
        clear()
        if let cache { try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true); DispatchQueue.global(qos: .utility).async { Self.prune(cache) } } }

    /// Old variants of models are never asked for again; a pruned one is simply built once more.
    private static func prune(_ dir: URL) { let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]; var total = 0
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []).filter { $0.pathExtension == "bricks" }.map { u in (u, try? u.resourceValues(forKeys: Set(keys))) }.sorted { ($0.1?.contentModificationDate ?? .distantPast) > ($1.1?.contentModificationDate ?? .distantPast) }
        for (u, v) in files { total += v?.fileSize ?? 0; if total > 64 << 20 { try? FileManager.default.removeItem(at: u) } } }

    // MARK: Memory

    private var gridWords: UnsafeMutablePointer<UInt32> { grid.contents().assumingMemoryBound(to: UInt32.self) }
    private var brickWords: UnsafeMutablePointer<UInt32> { bricks.contents().assumingMemoryBound(to: UInt32.self) }
    private var attrWords: UnsafeMutablePointer<Paint> { attrs.contents().assumingMemoryBound(to: Paint.self) }
    private var indexWords: UnsafeMutablePointer<UInt16> { indices.contents().assumingMemoryBound(to: UInt16.self) }
    private var modelRecords: UnsafeMutablePointer<ModelRecord> { models.contents().assumingMemoryBound(to: ModelRecord.self) }
    private static let unit = [4, 136, 8, 2]
    private func locked<T>(_ body: () throws -> T) rethrows -> T { gate.lock(); defer { gate.unlock() }; letGo(); return try body() }

    private func clear() { refusedAsks = []
        free = [[0..<capacity[0]], [2..<capacity[1] + 2], [0..<capacity[2]], [0..<capacity[3]]]; records = Array((1..<Self.recordCount).reversed()); live = [:]; used = 0; taken = [0, 0, 0, 0]
        memset(bricks.contents(), 0, 272); memset(bricks.contents() + 136, 255, 64) // brick 0 is empty, 1 solid and never seen
        modelRecords[0] = ModelRecord(origin: SIMD4(0, 0, 0, 1), dims: .zero, base: .zero) }
    /// Coarsest levels stay for good, so they are packed at the low end and all others come from the high end: one that
    /// stays must not cut the room that a large block leaves behind.
    private func take(_ k: Int, _ n: Int, stays: Bool) -> Range<Int>? {
        guard n > 0 else { return 0..<0 }; guard let i = stays ? free[k].firstIndex(where: { $0.count >= n }) : free[k].lastIndex(where: { $0.count >= n }) else { return nil }
        let r = free[k][i], got = stays ? r.lowerBound..<r.lowerBound + n : r.upperBound - n..<r.upperBound
        if r.count == n { free[k].remove(at: i) } else { free[k][i] = stays ? got.upperBound..<r.upperBound : r.lowerBound..<got.lowerBound }
        used += n * Self.unit[k]; taken[k] += n; return got }
    private func give(_ k: Int, _ r: Range<Int>) { guard !r.isEmpty else { return }; used -= r.count * Self.unit[k]; taken[k] -= r.count
        var lo = 0, hi = free[k].count; while lo < hi { let m = (lo + hi) / 2; if free[k][m].lowerBound < r.lowerBound { lo = m + 1 } else { hi = m } }
        let joinsNext = lo < free[k].count && free[k][lo].lowerBound == r.upperBound, joinsLast = lo > 0 && free[k][lo - 1].upperBound == r.lowerBound
        switch (joinsLast, joinsNext) {
        case (true, true): free[k][lo - 1] = free[k][lo - 1].lowerBound..<free[k][lo].upperBound; free[k].remove(at: lo)
        case (true, false): free[k][lo - 1] = free[k][lo - 1].lowerBound..<r.upperBound
        case (false, true): free[k][lo] = r.lowerBound..<free[k][lo].upperBound
        default: free[k].insert(r, at: lo) } }

    /// A picture up to three frames old may still be drawn from it.
    private func rested(_ e: Entry) -> Bool { e.stamp < frame - 3 && e.dependents == 0 }
    private func isPinned(_ e: Entry) -> Bool { e.level == Bricks.coarsest && e.users.contains { !$0.idle } }
    private func drop(_ e: Entry) { refusedAsks = []; for u in e.users { u.entries[e.level] = nil }; e.users = []; for k in 0..<4 { give(k, e.runs[k]) }; records.append(e.record); live[ObjectIdentifier(e)] = nil; if let b = e.base { b.dependents -= 1 } }
    /// Room for one block; the longest unseen blocks make way. Nil when everything left is on screen or the last parent of something.
    /// What found no room this frame. Searching again would walk every live entry for the same answer.
    private var refusedAsks: [[Int]] = []
    /// The last search failed only because blocks that have left the screen are still at rest: a few frames on there may be room.
    private var roomSoon = false
    private func reserve(_ ask: [Int], _ level: Int) -> (runs: [Range<Int>], record: Int)? {
        for k in 0..<4 where ask[k] > capacity[k] { refused += 1; return nil }
        // Only what is no smaller in any buffer must fail too: a model that lacked grid says nothing about one that needs bricks.
        if refusedAsks.contains(where: { old in (0..<4).allSatisfy { ask[$0] >= old[$0] } }) { refused += 1; return nil }
        var leaving: [Entry]?
        while true {
            if let record = records.last { var got: [Range<Int>] = []
                for k in 0..<4 { guard let r = take(k, ask[k], stays: level == Bricks.coarsest) else { break }; got.append(r) }
                if got.count == 4 { records.removeLast(); return (got, record) }
                for (k, r) in got.enumerated() { give(k, r) } }
            if leaving == nil { leaving = live.values.filter { rested($0) && !isPinned($0) }.sorted { $0.stamp > $1.stamp } }
            guard let old = leaving!.popLast() else { refused += 1; refusedAsks.append(ask); roomSoon = live.values.contains { $0.stamp < frame && $0.dependents == 0 && !isPinned($0) }; return nil }
            if !old.users.isEmpty { evicted += 1; changes += 1 }; drop(old) } }
    /// A coarser level that came in the place of this one may hold just the room it needs. Then it steps aside, once, and nothing takes its place until it is known whether that helped.
    private func giveUp(_ u: Unit, _ k: Int, _ need: [Int]) { let bit = UInt8(1) << UInt8(k); func fits(_ room: [Int]) -> Bool { (0..<4).allSatisfy { need[$0] <= room[$0] } }
        if !roomSoon { u.hoping = nil } else if u.hoping == nil { u.hoping = frame }
        // Whatever was at rest has left after five frames. What is still there then is in use after all.
        var soon = fits(capacity) && (roomSoon && frame - (u.hoping ?? frame) < 6 || u.entries.contains { $0?.leaving == true })
        if !soon, u.base == nil, u.yielded & bit == 0, let e = u.entries.first(where: { guard let e = $0 else { return false }; return e.level > k && e.level < Bricks.coarsest && e.users.count == 1 && e.dependents == 0 && fits((0..<4).map { capacity[$0] - taken[$0] + e.runs[$0].count }) }) ?? nil {
            e.leaving = true; u.yielded |= bit; changes += 1; soon = true }
        if soon { u.gaveUp &= ~bit } else { u.gaveUp |= bit } }
    private func attach(_ e: Entry, _ u: Unit) { detach(u, e.level); e.users.append(u); u.entries[e.level] = e; let bit = UInt8(1) << UInt8(e.level); u.gaveUp &= ~bit; u.yielded &= ~bit; u.hoping = nil; changes += 1 }
    private func detach(_ u: Unit, _ k: Int) { guard let e = u.entries[k] else { return }; e.users.removeAll { $0 === u }; u.entries[k] = nil; changes += 1 }
    private func announce(_ runs: [Range<Int>], _ record: Int, _ level: Int, base: Entry? = nil) -> Entry { let e = Entry(runs, record, level, frame, base: base); base?.dependents += 1; live[ObjectIdentifier(e)] = e; return e }

    // MARK: Loading

    private func ask(_ s: Packed.Shape) -> [Int] { let wide = s.palette > 65535; return [Int(s.cells), Int(s.bricks), wide ? Int(s.paints) + 1 : Int(s.palette), wide ? 0 : Int(s.paints)] }
    /// Unpack into reserved room. Needs no lock: nothing points here until the block is announced.
    private func write(_ p: Packed, _ r: (runs: [Range<Int>], record: Int)) -> Bool {
        let g = gridWords + r.runs[0].lowerBound, b = brickWords + r.runs[1].lowerBound * Block.words, a = attrWords + r.runs[2].lowerBound, i = indexWords + r.runs[3].lowerBound
        let head: (origin: SIMD3<Int>, dims: SIMD3<Int>, level: Int)?
        if p.wide { var palette = [Paint](repeating: 0, count: Int(p.shape.palette)), whole = [UInt32](repeating: 0, count: Int(p.shape.paints))
            head = palette.withUnsafeMutableBufferPointer { c in whole.withUnsafeMutableBufferPointer { w in p.expand(.init(grid: g, bricks: b, palette: c.baseAddress!, indices: nil, whole: w.baseAddress!)) } }
            guard head != nil, whole.allSatisfy({ Int($0) < palette.count }) else { return false }
            a[0] = Paints.neutral; for n in whole.indices { a[n + 1] = palette[Int(whole[n])] } // the first paint of a model is what a cut face without paint shows
            for n in 0..<Int(p.shape.bricks) { b[n * Block.words + 32] += 1 }
        } else { head = p.expand(.init(grid: g, bricks: b, palette: a, indices: i, whole: nil)) }
        guard let head else { return false }
        modelRecords[r.record] = ModelRecord(origin: SIMD4(SIMD3<Float>(head.origin), Float(1 << head.level)), dims: SIMD4(UInt32(head.dims.x), UInt32(head.dims.y), UInt32(head.dims.z), UInt32(r.runs[0].lowerBound)),
            base: SIMD4(UInt32(r.runs[1].lowerBound), UInt32(r.runs[2].lowerBound), UInt32(r.runs[3].lowerBound), p.wide ? 0 : 1))
        return true }
    private func undo(_ r: (runs: [Range<Int>], record: Int)) { refusedAsks = []; for k in 0..<4 { give(k, r.runs[k]) }; records.append(r.record) }

    /// Bring in one level of an authored model. Called with the gate held; lets go of it while unpacking unless `hold`.
    private func load(_ u: Unit, _ k: Int, hold: Bool = false) {
        guard u.entries[k] == nil, u.loading & 1 << UInt8(k) == 0, u.broken & 1 << UInt8(k) == 0 else { return }
        let packed: Packed
        switch u.source {
        case .building(let slabs): guard k == Bricks.coarsest else { return }; packed = Packed(Bricks.rough(slabs, u.frame))
        case .ready(let m): packed = m.levels[k] }
        let need = ask(packed.shape); guard let room = reserve(need, k) else { giveUp(u, k, need); return }
        u.loading |= 1 << UInt8(k); writers += 1; if !hold { gate.unlock() }
        let good = write(packed, room)
        if !hold { gate.lock() }; writers -= 1; u.loading &= ~(1 << UInt8(k)); gate.broadcast()
        guard good else { undo(room); repair(u, k); return }
        guard u.refs > 0 else { undo(room); return }
        attach(announce(room.runs, room.record, k), u) }
    /// The file is damaged here: build this model again from its slabs, or do without the level if those are gone too.
    private func repair(_ u: Unit, _ k: Int) {
        guard case .ready(let m) = u.source else { return }
        if let slabs = u.held ?? m.slabs.slabs() { u.source = .building(slabs); memory += 1; build(u) } else { u.broken |= 1 << UInt8(k) } }

    /// The unit's own entry for a level, sharing the authored one where no brick differs. Gate held.
    @discardableResult private func fetch(_ u: Unit, _ k: Int, hold: Bool = false) -> Bool {
        if u.entries[k] != nil { return true }
        guard let base = u.base else { load(u, k, hold: hold); return u.entries[k] != nil }
        if base.entries[k] == nil { load(base, k, hold: hold) }
        guard u.refs > 0, u.entries[k] == nil, let e = base.entries[k] else { return u.entries[k] != nil }
        return compose(u, k, e) }
    /// Grid of the authored level with this unit's bricks put in. Gate held.
    private func compose(_ u: Unit, _ k: Int, _ e: Entry) -> Bool {
        let list = u.patches[k]; if list.isEmpty { e.stamp = max(e.stamp, frame); attach(e, u); return true }
        let from = modelRecords[e.record]; var n = 0, paints = 0
        for p in list.values where p.occupied != .zero && !p.isBuried { n += 1; paints += p.paints.count }
        e.dependents += 1; defer { e.dependents -= 1 } // must not leave to make room for its own copy
        let need = [e.runs[0].count, n, paints, 0]; guard let r = reserve(need, k) else { giveUp(u, k, need); return false }
        let g = gridWords + r.runs[0].lowerBound; memcpy(g, gridWords + e.runs[0].lowerBound, e.runs[0].count * 4)
        var b = r.runs[1].lowerBound, a = r.runs[2].lowerBound
        // Bricks are numbered from 2 upwards from the record's base; 0 is empty and 1 is solid. New bricks may lie below the authored ones, so count from whichever comes first.
        let base = n > 0 ? min(from.base.x, UInt32(b)) : from.base.x, shift = from.base.x - base
        if shift > 0 { for i in 0..<e.runs[0].count where g[i] >= 2 { g[i] += shift } }
        for (cell, p) in list { if p.occupied == .zero { g[Int(cell)] = 0; continue }; if p.isBuried { g[Int(cell)] = 1; continue }
            let w = brickWords + b * Block.words
            for z in 0..<8 { (w[z * 2], w[z * 2 + 1]) = (UInt32(truncatingIfNeeded: p.occupied[z]), UInt32(p.occupied[z] >> 32)); (w[16 + z * 2], w[17 + z * 2]) = (UInt32(truncatingIfNeeded: p.open[z]), UInt32(p.open[z] >> 32)) }
            w[32] = UInt32(a); w[33] = 2; p.paints.withUnsafeBufferPointer { if let q = $0.baseAddress { memcpy(attrWords + a, q, $0.count * 8) } }
            g[Int(cell)] = UInt32(b) - base + 2; b += 1; a += p.paints.count }
        var m = from; m.base.x = base; m.dims.w = UInt32(r.runs[0].lowerBound); modelRecords[r.record] = m
        attach(announce(r.runs, r.record, k, base: e), u); return true }
    /// The coarsest level never waits for a frame. Gate held throughout, so it takes only what a few microseconds can bring.
    private func settle(_ u: Unit) { if !fetch(u, Bricks.coarsest, hold: true), u.broken >> 5 & 1 == 0, !owed.contains(where: { $0 === u }) { owed.append(u) } }
    private func wake() { guard asleep else { return }; asleep = false; for b in [grid, bricks, attrs, indices, models] { b.setPurgeableState(.nonVolatile) }; clear() }

    private func startWorkers() { while workers < mostWorkers, queue.count > workers { workers += 1; DispatchQueue.global(qos: .userInitiated).async { self.work() } } }
    private func work() { gate.lock(); defer { workers -= 1; gate.broadcast(); gate.unlock() }
        while let (u, k) = queue.popLast() { if u.refs > 0, !fetch(u, k), k + 1 < Bricks.coarsest, u.isOut(k) { queue.append((u, k + 1)) } } } // no room: the next coarser level, not the stand-in

    /// Gate held.
    private func build(_ u: Unit) { waiting.append(u); if building < 2 { building += 1; // A model that is missing from the shipped file may take its time, unless someone waits for the first picture.
        DispatchQueue.global(qos: mostWorkers > 3 ? .userInitiated : .utility).async { [self] in while let (u, slabs) = locked({ nextBuild() }) { finish(u, slabs) } } } }
    /// What stands in the scene comes first, and of that the largest: a street of new faces must not hold up the towers behind it.
    private func nextBuild() -> (Unit, [Slab])? {
        waiting.removeAll { $0.refs == 0 }
        func rank(_ u: Unit) -> (Int, Int) { let s = u.frame.high &- u.frame.low; return (u.placed >= 0 && u.placed >= frame - 1 ? 1 : 0, s.x * s.y + s.y * s.z + s.z * s.x) }
        while let i = waiting.indices.max(by: { rank(waiting[$0]) < rank(waiting[$1]) }) { let u = waiting.remove(at: i); if case .building(let slabs) = u.source { return (u, slabs) } }
        building -= 1; return nil }
    private func finish(_ u: Unit, _ slabs: [Slab]) { let began = DispatchTime.now().uptimeNanoseconds
        var model = BakedModel(slabs)
        if let cache { let file = cache.appendingPathComponent(Self.name(u.hash)); if (try? BakeFile.write(u.hash, model, to: file)) != nil, let kept = BakeFile(file)?.model(u.hash) { model = kept } } // mapped, so it leaves our memory
        locked { finished += 1; if let i = missedAt[u.hash], missed[i].order == nil { missed[i].order = finished; missed[i].milliseconds = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6 }
            u.source = .ready(model); memory += 1; guard u.refs > 0, !asleep else { return }
            // the rough stand-in stays until the true coarse level is in place
            let rough = u.entries[5]; u.entries[5] = nil; load(u, 5, hold: true)
            if u.entries[5] == nil { u.entries[5] = rough; owed.append(u) } else if let rough { rough.users.removeAll { $0 === u } }
            for d in units.values where d.base === u { if d.dirty != nil { refresh(d) } else if d.entries[5] === rough { detach(d, 5); settle(d) } }
            changes += 1 } }
    /// Say once, by name, what the store lacked, when the last of it is built: each is a model that install should have baked.
    private func tell() { guard told < missed.count, waiting.isEmpty, building == 0 else { return }
        let new = missed[told...], built = new.filter { $0.order != nil }.sorted { $0.boxes > $1.boxes }, names = built.prefix(40).map { "\($0.name.prefix(80)) (\($0.boxes) boxes, \(Int($0.milliseconds ?? 0)) ms)" }.joined(separator: "; "); told = missed.count
        Self.log.notice("the store lacked \(new.count) models; built \(built.count), the rest were cached: \(names, privacy: .public)") }
    private static func name(_ h: ContentHash) -> String { String(h.a, radix: 16) + String(h.b, radix: 16) + ".bricks" }

    // MARK: BrickStore

    var residentBytes: Int { locked { if memoryAt != memory { var n = 0; for u in contents.values { n += (u.held?.count ?? 0) * MemoryLayout<Slab>.stride; switch u.source { case .building(let s): n += s.count * MemoryLayout<Slab>.stride; case .ready(let m): n += m.levels.reduce(m.slabs.memory) { $0 + $1.memory } } }; for u in units.values where u.base != nil { for p in u.patches { for q in p.values { n += 160 + q.paints.count * 8 } } }; heldBytes = n; memoryAt = memory }; return used + models.length + solidBytes + heldBytes } }
    var version: Int { posted.withLock { $0.version } }

    func define(_ id: ModelID, _ boxes: [Box]?) -> Int? {
        let slabs = boxes.map { $0.compactMap(Slab.init) }
        guard let hash = slabs.map({ ContentHash($0) }) ?? shipped?.content(of: id) else { return locked { ids[id] } }
        if let known = locked({ () -> Int? in if let n = ids[id], units[n]?.hash == hash { return n }; return contents[hash].map { adopt(id, $0) } }) { return known }
        var found = shipped?.model(hash); if found == nil, let cache { found = BakeFile(cache.appendingPathComponent(Self.name(hash)))?.model(hash) }
        let lacked = shipped?.model(hash) == nil, unit: Unit
        if let found { unit = Unit(hash, found.frame, .ready(found)) } else if let slabs { unit = Unit(hash, Frame3(slabs), .building(slabs)) } else { return nil }
        if case .ready(let m) = unit.source, slabs == nil, m.levels[5].block() == nil, m.slabs.slabs() == nil { return nil }
        unit.held = slabs
        return locked { if let other = contents[hash] { return adopt(id, other) } // defined from another thread meanwhile
            if lacked, missedAt[hash] == nil { missedAt[hash] = missed.count; missed.append(Miss(name: id, boxes: slabs?.count ?? 0)) }
            wake(); contents[hash] = unit; let n = adopt(id, unit); settle(unit)
            if case .building = unit.source, unit.broken == 0, found == nil { build(unit) } else if unit.entries[5] == nil { settle(unit) }
            unit.held = nil; return n } }
    private func adopt(_ id: ModelID, _ u: Unit) -> Int {
        u.refs += 1; u.idle = false; changes += 1
        if let n = ids[id] { if let old = units.updateValue(u, forKey: n) { leave(old) }; return n }
        nextNumber += 1; ids[id] = nextNumber; units[nextNumber] = u; return nextNumber }
    private func leave(_ u: Unit) { u.refs -= 1; guard u.refs == 0 else { return }
        for k in 0..<6 { detach(u, k) }; if u.base == nil { contents[u.hash] = nil; memory += 1; if let s = u.solid { solidBytes -= s.bytes; u.solid = nil } }
        if let b = u.base { if !units.values.contains(where: { $0.base === b && $0 !== u }) { b.held = nil }; leave(b) } }

    func bounds(_ number: Int) -> (low: SIMD3<Float>, high: SIMD3<Float>) { locked { guard let f = units[number]?.frame else { return (.zero, .zero) }; return (SIMD3<Float>(f.low), SIMD3<Float>(f.high)) } }

    private func brickRow(_ u: Unit) -> [Int] {
        switch u.source {
        case .ready(let m): return (0..<Bricks.levels).map { Int(m.levels[$0].shape.bricks) }
        case .building: return (0..<Bricks.levels).map { let d = u.frame.dims($0); return max(1, d.x * d.y + d.y * d.z + d.x * d.z) } } }
    func bricks(_ number: Int, level: Int) -> Int { locked { guard let u = units[number], level >= 0, level < Bricks.levels else { return 0 }; return brickRow(u)[level] } }
    func brickCounts(_ numbers: [Int]) -> [Int: [Int]] { locked { var out: [Int: [Int]] = [:]; for n in numbers where out[n] == nil { out[n] = units[n].map { self.brickRow($0) } ?? [Int](repeating: 0, count: Bricks.levels) }; return out } }
    var brickCapacity: Int { capacity[1] }
    func resolve(_ number: Int, _ level: Int) -> (record: Int, level: Int) { locked { find(number, level) } }
    /// Thousands of answers for one turn at the lock. Nil when a loader holds it and `waits` is off: ask again next frame.
    func resolve(_ asked: [(number: Int, level: Int)]) -> [(record: Int, level: Int, building: Bool)]? { guard enter() else { return nil }; defer { gate.unlock() }
        return asked.map { let r = find($0.number, $0.level); var building = false; if let u = units[$0.number], case .building = (u.base ?? u).source { building = true }; return (r.record, r.level, building) } }
    private func find(_ number: Int, _ level: Int) -> (record: Int, level: Int) { guard let u = units[number] else { return (0, Bricks.coarsest) }
        wake(); u.idle = false; u.base?.idle = false; if u.entries[5] == nil { settle(u) }
        let l = min(max(level, 0), Bricks.coarsest)
        // where no brick differs, whatever the authored model has serves the copy too
        if u.entries[l] == nil, u.dirty == nil, u.patches[l].isEmpty, let e = u.base?.entries[l] { attach(e, u) }
        u.entries[l]?.leaving = false; func lacks(_ k: Int) -> Bool { u.entries[k]?.leaving ?? true }
        var k = l; while k < 6, lacks(k) { k += 1 }
        if k == 6 { k = l - 1; while k >= 0, lacks(k) { k -= 1 } }
        guard k >= 0, let e = u.entries[k] else { return (0, Bricks.coarsest) }
        e.stamp = max(e.stamp, frame); return (e.record, k) }

    /// How full the pool would be with these levels loaded, 1 = its fullest buffer has no room left. Far views run out of palette
    /// and close ones of grid long before bricks, so a plan must ask for all four. Coarsest levels stay and are always counted.
    func fill(_ want: [Int: Int]) -> Float { locked {
        var sum = [0, 0, 0, 0], seen = Set<ObjectIdentifier>(), levels: [ObjectIdentifier: UInt8] = [:]
        func add(_ u: Unit, _ k: Int) { let id = ObjectIdentifier(u); guard levels[id, default: 0] & 1 << UInt8(k) == 0 else { return }; levels[id, default: 0] |= 1 << UInt8(k)
            if case .ready(let m) = u.source { let a = ask(m.levels[k].shape); for i in 0..<4 { sum[i] += a[i] } } }
        for u in contents.values where !u.idle { add(u, Bricks.coarsest) }
        for (n, level) in want { guard let u = units[n], level >= 0, level < Bricks.levels else { continue }; add(u.base ?? u, level)
            // a damaged copy has a grid of its own and the bricks a blow has changed
            if let b = u.base, !u.patches[level].isEmpty, seen.insert(ObjectIdentifier(u)).inserted, case .ready(let m) = b.source { sum[0] += Int(m.levels[level].shape.cells); sum[1] += u.patches[level].count; for p in u.patches[level].values { sum[2] += p.paints.count } } }
        return (0..<4).map { Float(sum[$0]) / Float(capacity[$0]) }.max()! } }

    /// Nothing leaves between calls, because blocks only come to rest as this counts frames.
    func keep(shown: [(number: Int, level: Int)], wanted: [(number: Int, level: Int)], frame now: Int) { locked {
        wake(); if now > frame { frame = now; refusedAsks = [] } // blocks come to rest as frames pass
        queue.removeAll(keepingCapacity: true)
        for (i, list) in [shown, wanted].enumerated() { for w in list { guard let u = units[w.number], w.level >= 0, w.level <= Bricks.coarsest else { continue }; u.idle = false; (u.base ?? u).placed = frame
            if let e = u.entries[w.level] { if i == 1 { e.leaving = false } else if e.leaving { continue }; e.stamp = frame; e.base?.stamp = frame } else if i == 1 { queue.append((u, w.level)) } } }
        queue.reverse() // workers take from the end
        for e in live.values where e.users.isEmpty && rested(e) { drop(e) }
        if !owed.isEmpty { let again = owed; owed = []; for u in again where u.refs > 0 { if u.stale, let e = u.base?.entries[5] { u.stale = !compose(u, 5, e); if u.stale { owed.append(u) } } else { settle(u) } } }
        tell(); startWorkers() } }

    /// A defined model stays usable after this, it only stops holding its coarsest level. A damaged copy is gone for good.
    /// Happens at the next turn at the lock, so that nobody waits for it.
    func release(_ number: Int) { posted.withLock { $0.leaving.append(number) } }
    private func letGo() { let gone = posted.withLock { p in defer { if !p.leaving.isEmpty { p.leaving = [] } }; return p.leaving }
        for n in gone { guard let u = units[n] else { continue }; if u.base == nil { u.idle = true } else { units[n] = nil; leave(u) } } }

    func sleep() { locked { guard !asleep else { return }
        repeat { queue = []; if writers > 0 || workers > 0 { gate.wait() } } while writers > 0 || workers > 0
        asleep = true; owed = []
        for u in units.values { u.entries = .init(repeating: nil, count: 6) }; for u in contents.values { u.entries = .init(repeating: nil, count: 6); u.solid = nil; u.askedSolid = false; u.held = nil; memory += 1 }
        for e in live.values { e.users = [] }; live = [:]; used = 0; taken = [0, 0, 0, 0]; solidBytes = 0; changes += 1
        for b in [grid, bricks, attrs, indices, models] { b.setPurgeableState(.empty) } } }

    // MARK: Solidity

    func isSolid(_ number: Int, _ v: SIMD3<Int>) -> Bool { locked { guard let u = units[number] else { return false }
        let f = u.frame, c = v &- f.origin, d = f.dims(0); guard c.x >= 0, c.y >= 0, c.z >= 0, c.x >> 3 < d.x, c.y >> 3 < d.y, c.z >> 3 < d.z else { return false }
        let cell = ((c.z >> 3) * d.y + c.y >> 3) * d.x + c.x >> 3, word = (c.z & 7) * 2 + (c.y & 7) >> 2, bit = UInt32((c.y & 3) * 8 + (c.x & 7))
        if u.base != nil, let p = u.patches[0][Int32(cell)] { return p.occupied[c.z & 7] >> UInt64((c.y & 7) * 8 + (c.x & 7)) & 1 != 0 }
        let m = u.base ?? u
        if case .building(let slabs) = m.source { let q = SIMD3<Int16>(truncatingIfNeeded: v); return slabs.contains { all($0.low .<= q) && all($0.high .> q) } }
        if m.solid != nil { solidClock += 1; m.solid!.used = solidClock; let id = Int(m.solid!.grid[cell]); return id < 2 ? id == 1 : m.solid!.masks[(id - 2) * 16 + word] >> bit & 1 != 0 }
        if m.entries[0] == nil { wantSolid(m); if m.entries[5] == nil { wake(); settle(m) } }
        for k in 0..<6 { guard let e = m.entries[k] else { continue }
            let q = (v &>> SIMD3(repeating: k)) &- (f.origin &>> SIMD3(repeating: k)), r = modelRecords[e.record], id = gridWords[Int(r.dims.w) + ((q.z >> 3) * Int(r.dims.y) + q.y >> 3) * Int(r.dims.x) + q.x >> 3]
            return id < 2 ? id == 1 : brickWords[Int(id &- 2 &+ r.base.x) * Block.words + (q.z & 7) * 2 + (q.y & 7) >> 2] >> UInt32((q.y & 3) * 8 + (q.x & 7)) & 1 != 0 }
        return false } }
    /// People need floors to the texel at any zoom. Until this arrives, the coarser bricks answer.
    private func wantSolid(_ u: Unit) { guard !u.askedSolid, case .ready(let m) = u.source else { return }; u.askedSolid = true
        coarse.async { [self] in guard let b = m.levels[0].block() else { return }
            var s = Solid(grid: b.grid, masks: [], used: 0); s.masks.reserveCapacity(b.count * 16); for i in 0..<b.count { s.masks += b.bricks[i * Block.words..<i * Block.words + 16] }
            locked { guard u.refs > 0, u.askedSolid, u.solid == nil else { return }; solidClock += 1; s.used = solidClock; u.solid = s; solidBytes += s.bytes
                while solidBytes > Self.solidLimit, let old = contents.values.filter({ $0.solid != nil && $0 !== u }).min(by: { $0.solid!.used < $1.solid!.used }) { solidBytes -= old.solid!.bytes; old.solid = nil; old.askedSolid = false } } } }

    // MARK: Damage

    func edit(_ number: Int, _ edit: LocalEdit) -> (number: Int, low: SIMD3<Float>, high: SIMD3<Float>) {
        guard let (old, base, had, start) = locked({ () -> (Unit, Unit, [Slab]?, [Int32: Patch])? in guard let u = units[number] else { return nil }; let b = u.base ?? u; b.refs += 1; if case .building(let s) = b.source { return (u, b, s, u.patches[0]) }; return (u, b, b.held, u.patches[0]) }) else { return (number, .zero, .zero) }
        let slabs: [Slab] = had ?? { if case .ready(let m) = locked({ base.source }) { return m.slabs.slabs() ?? [] }; return [] }()
        var cuts = old.cuts, patches = start, box: (low: SIMD3<Int>, high: SIMD3<Int>)
        if let cut = Cut(edit) { box = cut.reach; Damage.carve(slabs, base.frame, cuts, [cut], box, &patches); cuts.append(cut) }
        else { guard case .restore(let fraction) = edit else { preconditionFailure() }; box = Damage.union(cuts)
            patches = [:]; if fraction >= 1 { cuts = [] } else { let z = Damage.floor(slabs, base.frame, cuts, box, fraction); for i in cuts.indices { cuts[i].floor = max(cuts[i].floor, z) }; Damage.carve(slabs, base.frame, [], cuts, box, &patches) } }
        let low = pointwiseMax(box.low, base.frame.low), high = pointwiseMin(box.high, base.frame.high), nothing = low.x >= high.x || low.y >= high.y || low.z >= high.z
        return locked { wake(); let u = Unit(base.hash, base.frame, base.source, base: base); u.refs = 1; u.cuts = cuts; u.patches = old.patches; u.patches[0] = patches; memory += 1; if base.held == nil { base.held = slabs }
            for k in 1..<6 { if let e = old.entries[k] { attach(e, u) } }
            if nothing { u.dirty = old.dirty } else if let d = old.dirty { u.dirty = (pointwiseMin(d.low, low), pointwiseMax(d.high, high)) } else { u.dirty = (low, high) }
            if cuts.isEmpty { u.dirty = nil; for k in 0..<6 { u.patches[k] = [:]; detach(u, k); if let e = base.entries[k] { attach(e, u) } } }
            else if let e = base.entries[0] { _ = compose(u, 0, e) }
            nextNumber += 1; units[nextNumber] = u; if u.entries[5] == nil { settle(u) }
            if u.dirty != nil { refresh(u) }
            return (nextNumber, nothing ? .zero : SIMD3<Float>(low), nothing ? .zero : SIMD3<Float>(high)) } }

    /// Bring the coarser levels up to date behind the drawing. A newer blow takes over what an older one left unfinished.
    private func refresh(_ u: Unit) { coarse.async { [self] in
        guard let (dirty, base, slabs, model, before) = locked({ () -> ((SIMD3<Int>, SIMD3<Int>), Unit, [Slab]?, BakedModel, [[Int32: Patch]])? in
            guard u.refs > 0, let d = u.dirty, let b = u.base, case .ready(let m) = b.source else { return nil }; return (d, b, b.held, m, u.patches) }) else { return }
        guard let source = slabs ?? model.slabs.slabs(), let patches = Damage.coarser(source, model, u.cuts, dirty, before) else { return }
        locked { guard u.refs > 0 else { return }; u.patches = patches; memory += 1; u.dirty = nil; guard !asleep else { return }
            for k in 1..<6 where u.entries[k] != nil || k == Bricks.coarsest {
                if k == Bricks.coarsest, base.entries[k] == nil { load(base, k, hold: true) }
                guard let e = base.entries[k] else { detach(u, k); continue }
                if !compose(u, k, e) { if k < Bricks.coarsest { detach(u, k) } else { u.stale = true; owed.append(u) } } }
            changes += 1 } } }
}

/// The arithmetic of blows, free of any shared state.
enum Damage {
    static func union(_ cuts: [Cut]) -> (low: SIMD3<Int>, high: SIMD3<Int>) { guard let f = cuts.first?.reach else { return (.zero, .zero) }
        return cuts.dropFirst().reduce(f) { let r = $1.reach; return (pointwiseMin($0.low, r.low), pointwiseMax($0.high, r.high)) } }
    /// Bricks of a level that a box of voxels touches, or nil.
    private static func range(_ low: SIMD3<Int>, _ high: SIMD3<Int>, _ origin: SIMD3<Int>, _ dims: SIMD3<Int>) -> (SIMD3<Int>, SIMD3<Int>)? {
        let a = pointwiseMax((low &- origin) &>> SIMD3(repeating: 3), .zero), b = pointwiseMin((high &- origin &- SIMD3(repeating: 1)) &>> SIMD3(repeating: 3), dims &- SIMD3(repeating: 1))
        return a.x <= b.x && a.y <= b.y && a.z <= b.z ? (a, b) : nil }

    /// Add `cuts` to a model that already has `before`; only bricks that come out different are written to `patches`.
    static func carve(_ slabs: [Slab], _ f: Frame3, _ before: [Cut], _ cuts: [Cut], _ box: (low: SIMD3<Int>, high: SIMD3<Int>), _ patches: inout [Int32: Patch]) {
        let dims = f.dims(0); guard let (a, b) = range(box.low, box.high, f.origin, dims) else { return }
        // one brick of margin: whether a face is open depends on its neighbours
        let one = SIMD3(repeating: 1), start = f.origin &+ (a &- one) &* 8, span = b &- a &+ SIMD3(repeating: 3)
        var l = Level(slabs, origin: start, dims: span), painted = [Bool](repeating: false, count: l.ref.count)
        for c in before { c.apply(&l, start, painted: &painted) }
        let occ0 = l.occupancy(), open0 = l.exposure(occ0); painted = .init(repeating: false, count: l.ref.count)
        for c in cuts { c.apply(&l, start, painted: &painted) }
        let occ = l.occupancy(), open = l.exposure(occ)
        for z in a.z...b.z { for y in a.y...b.y { for x in a.x...b.x { let i = l.index(x - a.x + 1, y - a.y + 1, z - a.z + 1)
            if occ[i] != occ0[i] || open[i] != open0[i] || painted[i] { patches[Int32((z * dims.y + y) * dims.x + x)] = l.patch(i, occ[i], open[i]) } } } } }

    /// The height below which `fraction` of everything ever cut away lies.
    static func floor(_ slabs: [Slab], _ f: Frame3, _ cuts: [Cut], _ box: (low: SIMD3<Int>, high: SIMD3<Int>), _ fraction: Float) -> Int {
        guard fraction > 0, let (a, b) = range(box.low, box.high, f.origin, f.dims(0)) else { return Int.min }
        let start = f.origin &+ a &* 8; var l = Level(slabs, origin: start, dims: b &- a &+ SIMD3(repeating: 1)), painted = [Bool](repeating: false, count: l.ref.count)
        let whole = l.occupancy(); for var c in cuts { c.floor = Int.min; c.char = false; c.apply(&l, start, painted: &painted) }
        let left = l.occupancy(); var gone = [Int](repeating: 0, count: l.dims.z * 8)
        for i in whole.indices { let z = i / (l.dims.x * l.dims.y); for k in 0..<8 { gone[z * 8 + k] += (whole[i][k] & ~left[i][k]).nonzeroBitCount } }
        let goal = Int((Float(gone.reduce(0, +)) * fraction).rounded(.up)); var sum = 0
        for (z, n) in gone.enumerated() { sum += n; if sum >= goal { return start.z + z + 1 } }
        return start.z + gone.count }

    /// Levels 1...5 after a blow inside `dirty`: each is halved from the one below, but only around the blow. Nil if the bake is damaged.
    static func coarser(_ slabs: [Slab], _ model: BakedModel, _ cuts: [Cut], _ dirty: (SIMD3<Int>, SIMD3<Int>), _ before: [[Int32: Patch]]) -> [[Int32: Patch]]? {
        var out = before, (low, high) = dirty, below: Block?; let f = model.frame, two = SIMD3(repeating: 2)
        for k in 1..<6 {
            guard let whole = model.levels[k].block() else { return nil }
            // a voxel reaches the cells next to its own: through open faces, and through thin parts blended into them
            low = (low &>> SIMD3(repeating: 1)) &- two; high = ((high &+ SIMD3(repeating: 1)) &>> SIMD3(repeating: 1)) &+ two
            guard let (a, b) = range(low, high, whole.origin, whole.dims) else { below = whole; continue }
            let first = a &* 2 &- two, span = (b &- a &+ SIMD3(repeating: 3)) &* 2; var l: Level
            if k == 1 { let start = f.origin &+ first &* 8; l = Level(slabs, origin: start, dims: span); var painted = [Bool](repeating: false, count: l.ref.count); for c in cuts { c.apply(&l, start, painted: &painted) } }
            else { l = Level(span); let d = below!.dims
                for z in max(first.z, 0)..<min(first.z + span.z, d.z) { for y in max(first.y, 0)..<min(first.y + span.y, d.y) { for x in max(first.x, 0)..<min(first.x + span.x, d.x) { let cell = (z * d.y + y) * d.x + x
                    l.set(l.index(x - first.x, y - first.y, z - first.z), out[k - 1][Int32(cell)] ?? below!.patch(cell)) } } } }
            let h = l.halved(whole: false), occ = h.occupancy(), open = h.exposure(occ), d = whole.dims
            for z in a.z...b.z { for y in a.y...b.y { for x in a.x...b.x { let cell = (z * d.y + y) * d.x + x, i = h.index(x - a.x + 1, y - a.y + 1, z - a.z + 1), p = h.patch(i, occ[i], open[i])
                out[k][Int32(cell)] = p == whole.patch(cell) ? nil : p } } }
            below = whole }
        return out }
}

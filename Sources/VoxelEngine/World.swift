import Foundation
import simd

/// Texels per world unit, the engine's inner measure.
let texels: Float = 36

/// A box in world texels.
struct Extent { var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
    var isEmpty: Bool { !(low.x <= high.x) }
    mutating func add(_ o: Extent) { low = simd_min(low, o.low); high = simd_max(high, o.high) }
    func meets(_ o: Extent) -> Bool { all(low .<= o.high) && all(o.low .<= high) }
    /// Rectangle on the app's projected plane.
    var projected: (low: SIMD2<Float>, high: SIMD2<Float>) { let a = low / texels, b = high / texels
        return (SIMD2((a.x - b.y) * 5.5 + 250, (a.x + a.y) * 3.4 - b.z * 5.5 + 30), SIMD2((b.x - a.y) * 5.5 + 250, (b.x + b.y) * 3.4 - a.z * 5.5 + 30)) }
    /// This box and everything it can shade down to height `floor`, in pieces about its own size: one box around a long shadow would be mostly empty.
    func shaded(_ lean: SIMD2<Float>, floor: Float) -> [Extent] { let fall = max(0, high.z - floor), reach = simd_abs(lean) * fall, size = max(high.x - low.x, high.y - low.y, 36), n = min(32, max(1, Int((max(reach.x, reach.y) / size).rounded(.up)))), least = min(low.z, floor)
        return (0..<n).map { k in let a = fall * Float(k) / Float(n), b = fall * Float(k + 1) / Float(n), p = lean * a, q = lean * b
            return Extent(low: SIMD3(low.xy + simd_min(p, q), max(least, low.z - b)), high: SIMD3(high.xy + simd_max(p, q), high.z - a)) } }
}
extension SIMD3 where Scalar == Float { var xy: SIMD2<Float> { SIMD2(x, y) } }
extension SIMD4 where Scalar == Float { var xyz: SIMD3<Float> { SIMD3(x, y, z) } }

struct Terrain {
    var origin = SIMD2<Float>.zero, cell: Float = 1, columns = 0, rows = 0, lowest: Float = 0, highest: Float = 0
    var surface: [SIMD2<Float>] = [], paint: [UInt32] = [] // height and water, texels
    /// The same as first given, so that a patch can hand the ground back. Shares its memory until the first patch.
    private var native: (surface: [SIMD2<Float>], paint: [UInt32]) = ([], [])
    /// Which blocks of 8 x 8 cells hold any water, and how low it lies.
    private var wet: [Bool] = []; private(set) var sea: Float = .infinity
    /// One for each cell once anybody has given one; empty in a city nobody plays god in.
    private(set) var skins: [SIMD4<UInt32>] = []
    /// `paint` as the shaders read it, see paintAndShoals; made when first asked for.
    private(set) var told: [UInt32] = []
    init() {}
    init(origin o: SIMD2<Float>, cell c: Float, columns n: Int, heights: [Float], paint p: [UInt32], water: [Float]) {
        precondition(n > 0 && heights.count % n == 0 && p.count == heights.count && water.count == heights.count, "terrain arrays must agree")
        (origin, cell, columns, rows, paint) = (o * texels, c * texels, n, heights.count / n, p)
        surface = zip(heights, water).map { SIMD2($0 * texels, $1 < -1000 ? -1e9 : $1 * texels) }; native = (surface, paint)
        for s in surface { let top = max(s.x, s.y); lowest = min(lowest, top); highest = max(highest, top) }
        wet = .init(repeating: false, count: (columns / 8 + 1) * (rows / 8 + 1))
        for y in 0..<rows { for x in 0..<columns { let s = surface[y * columns + x]; if s.y >= s.x { wet[y / 8 * (columns / 8 + 1) + x / 8] = true; sea = min(sea, s.y) } } } }
    /// What a patch did: the cells whose shape changed and those that only look different, with everything that stood there before or stands there now.
    struct Patched { let shape: Extent?, looks: Extent?, rows: ClosedRange<Int>, shores: Bool }
    /// A rectangle of cells anew, in place. A height that is not a number means the shape the cell had at first, and without a pattern also its first paint.
    mutating func patch(_ low: SIMD2<Int32>, _ size: SIMD2<Int32>, _ heights: [Float], _ p: [UInt32], _ water: [Float], _ skin: [GroundSkin]) -> Patched? {
        let w = Int(size.x), h = Int(size.y), x0 = Int(low.x), y0 = Int(low.y)
        guard w > 0, h > 0, x0 >= 0, y0 >= 0, x0 + w <= columns, y0 + h <= rows, heights.count == w * h, p.count == w * h, water.count == w * h, skin.count == w * h else { return nil }
        if skins.isEmpty, skin.contains(where: { !$0.isPlain }) { skins = .init(repeating: .zero, count: columns * rows) }
        var shape = Extent(), looks = Extent(), shores = false, a = Int.max, b = -1
        for y in 0..<h { for x in 0..<w { let k = (y0 + y) * columns + x0 + x, j = y * w + x, old = surface[k], keeps = heights[j].isNaN
            let new = keeps ? native.surface[k] : SIMD2(heights[j] * texels, water[j] < -1000 ? -1e9 : water[j] * texels), tone = keeps && skin[j].pattern == .none ? native.paint[k] : p[j], over = skins.isEmpty ? false : skins[k] != skin[j].bits
            guard new != old || tone != paint[k] || over else { continue }
            let at = origin + SIMD2(Float(x0 + x), Float(y0 + y)) * cell, box = Extent(low: SIMD3(at, min(max(old.x, old.y), max(new.x, new.y), old.x, new.x)), high: SIMD3(at + cell, max(old.x, old.y, new.x, new.y)))
            if new != old { shape.add(box); let top = max(new.x, new.y); lowest = min(lowest, top); highest = max(highest, top); if new.y >= new.x { wet[(y0 + y) / 8 * (columns / 8 + 1) + (x0 + x) / 8] = true; sea = min(sea, new.y) }; if isOpen(old) != isOpen(new) { shores = true } } else { looks.add(box) }
            surface[k] = new; paint[k] = tone; if !skins.isEmpty { skins[k] = skin[j].bits }; if !told.isEmpty { told[k] = told[k] & 0xE000_0000 | tone & 0x1FFF_FFFF }; a = min(a, y0 + y); b = max(b, y0 + y) } }
        guard b >= 0 else { return nil }
        if shores, !told.isEmpty { let r = reach, x1 = max(0, x0 - r), x2 = min(columns - 1, x0 + w - 1 + r), y1 = max(0, y0 - r), y2 = min(rows - 1, y0 + h - 1 + r), new = paintAndShoals(x1, y1, x2, y2), n = x2 - x1 + 1
            for y in y1...y2 { for x in x1...x2 { told[y * columns + x] = new[(y - y1) * n + x - x1] } }; a = min(a, y1); b = max(b, y2) }
        return Patched(shape: shape.isEmpty ? nil : shape, looks: looks.isEmpty ? nil : looks, rows: a...b, shores: shores) }
    mutating func tell() { if told.isEmpty, columns > 0 { told = paintAndShoals() } }
    /// Water deep enough that no foam gathers over it.
    private func isOpen(_ s: SIMD2<Float>) -> Bool { s.y > -1e8 && (s.y > -8 * texels || s.x < s.y - 1.3 * texels) }
    /// How many cells away a bank can still matter.
    private var reach: Int { Int((7 * texels / cell).rounded(.up)) + 1 }
    /// The rings of fxShore in Water.metal, in world units.
    private static let rings: [Float] = [0.4, 1.2, 2.2, 3.4, 5, 7]
    /// The paint, and in its top three bits the first of those rings that could meet a shoal or a bank from anywhere in the cell. 7: not even the 6.5 units of its first looks can.
    /// Most of the bay is open water, and without this every sample of it searches the map each time it is lit.
    func paintAndShoals() -> [UInt32] { columns > 0 && rows > 0 ? paintAndShoals(0, 0, columns - 1, rows - 1) : [] }
    private func paintAndShoals(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> [UInt32] {
        let reach = reach, none = reach + 1, wide = x1 - x0 + 1, high = y1 - y0 + 1, w = wide + 2 * reach, h = high + 2 * reach
        // How many whole cells lie between a cell and the nearest shoal of its row. Beyond the map everything counts as one, as it does in the shader.
        var across = [Int32](repeating: 0, count: w * h)
        for y in max(0, y0 - reach)...min(rows - 1, y1 + reach) { let row = (y - y0 + reach) * w; for x in max(0, x0 - reach)...min(columns - 1, x1 + reach) where isOpen(surface[y * columns + x]) { across[row + x - x0 + reach] = Int32(none) }
            for x in 1..<w { across[row + x] = min(across[row + x], across[row + x - 1] + 1) }
            for x in (0..<w - 1).reversed() { across[row + x] = min(across[row + x], across[row + x + 1] + 1) } }
        // Two cells next to each other may touch, so the gap between two points is one cell less each way. A hundredth to spare for rounding.
        let least = Self.rings.map { let r = $0 * texels / cell + 0.01; return r * r }, open = 6.5 * texels / cell + 0.01
        return across.withUnsafeBufferPointer { across in (0..<wide * high).map { i in let x = i % wide + reach, y = i / wide + reach; var best = Float.infinity
            for d in -reach...reach { let a = Float(max(0, across[(y + d) * w + x] - 1)), b = Float(max(0, abs(d) - 1)); best = min(best, a * a + b * b) }
            let first = best > open * open ? 7 : least.firstIndex { $0 >= best } ?? 7
            return paint[(y0 + i / wide) * columns + x0 + i % wide] & 0x1FFF_FFFF | UInt32(first) << 29 } } }
    /// Is there water anywhere under this box?
    func isWet(_ e: Extent) -> Bool { guard sea < .infinity else { return false }; let a = (e.low.xy - origin) / cell / 8, b = (e.high.xy - origin) / cell / 8, x0 = max(0, Int(a.x.rounded(.down))), x1 = min(columns / 8, Int(b.x.rounded(.down))), y0 = max(0, Int(a.y.rounded(.down))), y1 = min(rows / 8, Int(b.y.rounded(.down)))
        guard x0 <= x1, y0 <= y1 else { return false }; for y in y0...y1 { for x in x0...x1 where wet[y * (columns / 8 + 1) + x] { return true } }; return false }
    /// Ground or water at a point, nil off the land.
    func height(_ p: SIMD2<Float>) -> SIMD2<Float>? { guard columns > 0 else { return nil }; let q = (p - origin) / cell, x = Int(q.x.rounded(.down)), y = Int(q.y.rounded(.down))
        return x >= 0 && y >= 0 && x < columns && y < rows ? surface[y * columns + x] : nil }
}

/// One instance and what the renderer needs to know about it.
struct Body { var id: InstanceID, instance: Instance, number: Int, slot: Int, wanted = 5, shown = -1, record = 0
    var box = Extent()
    /// Movers are drawn over the kept surface; settled bodies are part of it.
    var moving = false, settledAt = 0.0
    var from = SIMD3<Float>.zero, to = SIMD3<Float>.zero, start = 0.0, duration = 0.0
    /// Private model after damage, and edits still being worked on.
    var damaged = false, busy = 0
    /// Out of sight until its model is built, because the view was opening when it came.
    var veiled = false
    /// Its level must be looked up again.
    var due = false
    /// The lists in use hold it, but it is still drawn as a mover until its tiles can take it over.
    var listed = false }
/// A chore that may not take longer than its share of a frame.
struct Share { private let end: UInt64
    /// Nil: as long as it takes.
    init(_ milliseconds: Double?) { end = milliseconds.map { DispatchTime.now().uptimeNanoseconds + UInt64($0 * 1e6) } ?? .max }
    var isEndless: Bool { end == .max }
    var isSpent: Bool { end != .max && DispatchTime.now().uptimeNanoseconds >= end } }
/// Where the camera looks: chores begin there and work outwards.
struct Focus { let middle: SIMD2<Float>, reach: Float
    /// Places of `boxes` from the nearest to the farthest, in 64 steps, which is much cheaper than sorting.
    func order(_ boxes: some Collection<Extent>) -> [Int] { var rings = [UInt8](), start = [Int](repeating: 0, count: 65); rings.reserveCapacity(boxes.count)
        for b in boxes { let r = b.projected, d = simd_max(simd_max(r.low - middle, middle - r.high), .zero), k = Int(min(63, simd_length(d) / reach * 32)); rings.append(UInt8(k)); start[k + 1] += 1 }
        for k in 1...64 { start[k] += start[k - 1] }
        var out = [Int](repeating: 0, count: rings.count); for (n, k) in rings.enumerated() { out[start[Int(k)]] = n; start[Int(k)] += 1 }; return out } }

/// The scene as last described by SceneChange. Used by one thread; `Query` reads a locked copy.
final class World {
    private(set) var bodies: [Body] = [], index: [InstanceID: Int] = [:]
    var slots: [Slot] = [Slot()], lit: [UInt32] = [0], lamps: [Lamp] = [], sky = Sky(), plumes: [Plume] = [], terrain = Terrain()
    /// When the plumes were told, and the cells of ground that burn, glow or sparkle.
    var plumesAt = 0.0, hasClouds = false; let embers = Embers()
    let store: BrickStore
    /// The sky the picture is lit with, and its table. It follows `sky` in steps just too small to see, because each step lights the whole view again.
    private(set) var drawn = Sky(), table = SkyTable(Sky())
    /// Lists are numbered in the order they were begun. A slot given up is used again only once lists begun later are in use: older ones may still name it.
    private(set) var listsBegun = 0; private var listsInUse = 0
    private var free: [(slot: Int, frame: Int, lists: Int)] = [], numbers: [ModelID: Int] = [:], litAt: [Int: Range<Int>] = [:]
    /// What changed since the renderer last looked.
    struct Changes { var traced: [Extent] = [], relit: [Extent] = [], everything = false, light = false, sun = false, ground = false, settled = false, lamps = false, bodies = false, ink = false, inked: [CGRect] = [], rows: ClosedRange<Int>? }
    var changes = Changes(), frame = 0, now = 0.0
    // Damage is worked out on its own queue; the old bricks stay on screen until it is ready.
    private let smithy = DispatchQueue(label: "voxel.edits", qos: .userInitiated), done = NSLock()
    private nonisolated(unsafe) var finished: [(id: InstanceID, number: Int, low: SIMD3<Float>, high: SIMD3<Float>)] = []
    init(_ store: BrickStore) { self.store = store }

    /// Voxels of level 0 to world texels, through yaw, scale and deck tilt.
    static func place(_ i: Instance, _ low: SIMD3<Float>, _ high: SIMD3<Float>) -> Extent {
        let a = Float(i.yaw & 15) * .pi / 8, c = cos(a), s = sin(a); var e = Extent()
        for k in 0..<4 { let x = (k & 1 == 0 ? low.x : high.x) * i.scale, y = (k & 2 == 0 ? low.y : high.y) * i.scale, p = SIMD2(c * x - s * y, s * x + c * y), lean = simd_dot(p, i.tilt)
            e.add(Extent(low: SIMD3(p, low.z * i.scale + lean), high: SIMD3(p, high.z * i.scale + lean))) }
        e.low += i.position * texels; e.high += i.position * texels; return e }

    // MARK: Slots
    private func takeSlot() -> Int { if let f = free.first, f.frame < frame - 240, f.lists < listsInUse { free.removeFirst(); return f.slot }; slots.append(Slot()); return slots.count - 1 }
    /// Kept rays may still name a slot, so it points at the empty model now and is reused much later.
    private func retire(_ slot: Int) { slots[slot].high.w = 0; free.append((slot, frame, listsBegun)) }
    /// Many slots wait for new lists.
    var isCrowdedOut: Bool { free.count > 1024 && free[0].lists >= listsInUse }
    private func write(_ n: Int) { let b = bodies[n], i = b.instance, a = Float(i.yaw & 15) * .pi / 8
        let words = i.lit.flatMap { [UInt32(truncatingIfNeeded: $0), UInt32($0 >> 32)] }; var at = litAt[b.slot] ?? 0..<0
        if words.count > at.count { at = lit.count..<lit.count + words.count; lit += words; litAt[b.slot] = at } else { for (k, w) in words.enumerated() { lit[at.lowerBound + k] = w } }
        var flags: UInt32 = (i.solid ? 1 : 0) | (i.castsShadow ? 2 : 0) | (i.outline ? 4 : 0) | (i.flat ? 8 : 0)
        if i.catchesSnow { flags |= 16 }
        if i.deciduous { flags |= 32 }
        slots[b.slot] = Slot(pivot: SIMD4(i.position * texels, i.scale), rot: SIMD4(snap(cos(a)), snap(sin(a)), i.tilt.x, i.tilt.y), low: SIMD4(b.box.low, 0), high: SIMD4(b.box.high, i.opacity > 0 ? Float(b.record) : 0),
                             wear: SIMD4(UInt32(min(15, i.snow)) | flags << 8, UInt32(at.lowerBound), UInt32(words.count), i.glow.map { $0 & 0xFFFFFF | 1 << 24 } ?? 0)) }
    private func snap(_ x: Float) -> Float { abs(x) < 1e-6 ? 0 : x }
    private var sizes: [Int: (low: SIMD3<Float>, high: SIMD3<Float>)] = [:] // asking the store may mean waiting for a loader
    private func size(_ number: Int) -> (low: SIMD3<Float>, high: SIMD3<Float>) { if let s = sizes[number] { return s }; let s = store.bounds(number); sizes[number] = s; return s }
    private func release(_ number: Int) { sizes[number] = nil; store.release(number) }
    private func measure(_ n: Int) { let r = size(bodies[n].number); bodies[n].box = Self.place(bodies[n].instance, r.low, r.high) }

    // MARK: Changes
    private let preparing = NSLock()
    private nonisolated(unsafe) var prepared: [ModelID: Int] = [:], seen: Set<ModelID> = [] // both guarded by `preparing`
    /// Unpack the models in `list` on the caller's thread, before `apply` gets the same list on the drawing thread. A model that replaces one on screen is left to `apply`,
    /// unless nothing is on screen yet (`all`).
    func prepare(_ list: [SceneChange], all: Bool) { var fresh: [(id: ModelID, boxes: [Box])] = []
        for case let .define(id, boxes) in list {
            if boxes.isEmpty { preparing.withLock { _ = seen.remove(id) }; continue }
            if preparing.withLock({ seen.insert(id).inserted }) || all { fresh.append((id, boxes)) } }
        let work = Unchecked((fresh, store)), n = fresh.count, some = min(n, max(2, ProcessInfo.processInfo.activeProcessorCount - 2))
        DispatchQueue.concurrentPerform(iterations: some) { [self] k in for i in stride(from: k, to: n, by: some) { let (id, boxes) = work.value.0[i]
            if let n = work.value.1.define(id, boxes) { preparing.withLock { prepared[id] = n } } } } }
    func apply(_ list: [SceneChange], at time: Double) { now = time
        for c in list { switch c {
            case let .define(id, boxes): if boxes.isEmpty { if let n = numbers.removeValue(forKey: id) { for b in bodies where b.instance.model == id { remove(b.id) }; release(n) } }
                else { let ready = preparing.withLock { prepared.removeValue(forKey: id) }, old = numbers[id]; numbers[id] = ready ?? store.define(id, boxes); if let n = numbers[id] { sizes[n] = nil }
                    // Only a model that was there before can already stand somewhere.
                    if let old { for n in bodies.indices where bodies[n].instance.model == id && !bodies[n].damaged { mark(n); bodies[n].number = numbers[id]!; refresh(n) }; if old != numbers[id] { release(old) } } }
            case let .put(id, i): put(id, i)
            case let .move(id, to, yaw, duration): move(id, to, yaw, Double(duration))
            case let .remove(id): remove(id)
            case let .edit(id, e): edit(id, e)
            case let .lights(l): relamp(l)
            case let .sky(s): guard s != sky else { continue }; sky = s; let t = SkyTable(s), was = drawn
                let body = t.besidesFlash(from: table) || abs(s.shadowOpacity - was.shadowOpacity) > 1 / 256 || (s.shadowOpacity > 0) != (was.shadowOpacity > 0) || s.shadowsOnBuildings != was.shadowsOnBuildings || s.contactShadows != was.contactShadows
                if body || t.values[SkyTable.flashField].x != table.values[SkyTable.flashField].x { table = t; drawn = s; drawn.shadow = was.shadow }
                if body { changes.light = true } // a bolt alone is applied when the picture is shown
                // A sun ray's far end moves by less than two texels on the tallest tower.
                if simd_reduce_max(simd_abs(s.shadow - was.shadow)) > 0.004 { drawn.shadow = s.shadow }
                if (drawn.shadowOpacity > 0) != (was.shadowOpacity > 0) || drawn.contactShadows != was.contactShadows { changes.sun = true }
            case let .plumes(p): plumes = p; plumesAt = time; hasClouds = p.contains { $0.kind == .cloud }
            case let .terrain(origin, cell, columns, heights, paint, water): terrain = Terrain(origin: origin, cell: cell, columns: columns, heights: heights, paint: paint, water: water); changes.ground = true; changes.everything = true; changes.rows = nil; embers.clear()
            case let .patch(low, size, heights, paint, water, skin): patch(low, size, heights, paint, water, skin) } } }
    /// Only what shows these cells is drawn again. A raised cell shades its neighbours, and a new bank is felt across the water beside it.
    private func patch(_ low: SIMD2<Int32>, _ size: SIMD2<Int32>, _ heights: [Float], _ paint: [UInt32], _ water: [Float], _ skin: [GroundSkin]) {
        guard let p = terrain.patch(low, size, heights, paint, water, skin) else { return }
        embers.note(terrain, low, size); changes.rows = changes.rows.map { min($0.lowerBound, p.rows.lowerBound)...max($0.upperBound, p.rows.upperBound) } ?? p.rows
        func wider(_ e: Extent, _ by: Float) -> Extent { Extent(low: e.low - SIMD3(by, by, 0) * texels, high: e.high + SIMD3(by, by, 0) * texels) }
        if let e = p.shape { changes.traced.append(wider(e, 0.6)); changes.relit.append(wider(e, p.shores ? 7.5 : 2.5)) }
        if let e = p.looks { changes.relit.append(wider(e, 0.6)) } }
    /// The store's number for a model the scene has defined, or nil.
    func modelNumber(_ id: ModelID) -> Int? { numbers[id] }
    private func number(_ id: ModelID) -> Int? { if let n = numbers[id] { return n }; let n = store.define(id, nil); numbers[id] = n; return n }
    /// The body's picture and shadow are out of date where it stands. Movers are redrawn every frame anyway.
    private func mark(_ n: Int) { if !bodies[n].moving, bodies[n].shown >= 0 || bodies[n].record > 0 { changes.traced.append(bodies[n].box) } }
    private func refresh(_ n: Int) { measure(n); bodies[n].shown = -1; if bodies[n].moving { bodies[n].settledAt = now }; changes.bodies = true; write(n); mark(n); changes.settled = changes.settled || !bodies[n].moving }

    private func put(_ id: InstanceID, _ i: Instance) { guard let model = number(i.model) else { assertionFailure("instance \(id) names unknown model \(i.model)"); return }
        changes.bodies = true
        guard let n = index[id] else { let slot = takeSlot(); index[id] = bodies.count
            // New bodies start as movers, so they show at once; they settle into the kept surface when its lists are next rebuilt.
            bodies.append(Body(id: id, instance: i, number: model, slot: slot, moving: true, settledAt: now)); measure(bodies.count - 1); write(bodies.count - 1); return }
        let old = bodies[n].instance; guard old != i else { return }
        if old.model == i.model, old.position == i.position || bodies[n].duration > 0, old.yaw == i.yaw || bodies[n].duration > 0, old.scale == i.scale, old.tilt == i.tilt, old.solid == i.solid, old.castsShadow == i.castsShadow, (old.opacity > 0) == (i.opacity > 0) {
            var next = i; if bodies[n].duration > 0 { next.position = old.position; next.yaw = old.yaw }; bodies[n].instance = next; write(n); if !bodies[n].moving { changes.relit.append(bodies[n].box) }; return }
        if !bodies[n].moving || bodies[n].listed { unsettle(n) }
        var next = i; if bodies[n].duration > 0, old.model != i.model { next.position = old.position }
        bodies[n].instance = next; if old.model != i.model || !bodies[n].damaged { bodies[n].number = model; bodies[n].damaged = false; bodies[n].shown = -1 }
        bodies[n].settledAt = now; measure(n); write(n) }
    /// Take a settled body out of the kept surface: its old slot goes empty and it carries on as a mover in a new one.
    private func unsettle(_ n: Int) { changes.traced.append(bodies[n].box); retire(bodies[n].slot); litAt[bodies[n].slot] = nil; bodies[n].slot = takeSlot(); bodies[n].moving = true; bodies[n].listed = false; changes.bodies = true; bodies[n].settledAt = now }
    private func move(_ id: InstanceID, _ to: SIMD3<Float>, _ yaw: UInt8, _ duration: Double) { guard let n = index[id] else { return }
        if !bodies[n].moving || bodies[n].listed { if bodies[n].instance.position == to && bodies[n].instance.yaw == yaw { return }; unsettle(n) }
        bodies[n].instance.yaw = yaw; bodies[n].from = bodies[n].instance.position; bodies[n].to = to; bodies[n].start = now; bodies[n].duration = max(duration, 1e-6); bodies[n].settledAt = now + duration }
    private func remove(_ id: InstanceID) { guard let n = index.removeValue(forKey: id) else { return }; let b = bodies[n]
        if !b.moving || b.listed { changes.traced.append(b.box) }; changes.bodies = true; if b.damaged { release(b.number) }; retire(b.slot); litAt[b.slot] = nil
        let last = bodies.removeLast(); if n < bodies.count { bodies[n] = last; index[last.id] = n } }
    private func relamp(_ list: [Light]) { let next = list.map { l -> Lamp in let yaw = l.beam.map { Float($0) * (2 * .pi / 256) }
            return Lamp(point: SIMD4(l.position, l.radius) * texels, colour: SIMD4(Float(l.color >> 16 & 255), Float(l.color >> 8 & 255), Float(l.color & 255), l.intensity), beam: SIMD4(yaw.map { cos($0) } ?? 0, yaw.map { sin($0) } ?? 0, 0.53, yaw == nil ? 0 : 1)) }
        guard next != lamps else { return }; let before = Set(lamps), after = Set(next)
        // Only the reach of lamps that changed needs new light.
        for l in before.symmetricDifference(after) { let p = l.point, r = SIMD3<Float>(repeating: p.w); changes.relit.append(Extent(low: p.xyz - r, high: p.xyz + r)) }
        lamps = next; changes.lamps = true }

    // MARK: Damage
    private func edit(_ id: InstanceID, _ e: Edit) { guard let n = index[id] else { return }; let mine = LocalEdit(e, in: bodies[n].instance)
        bodies[n].busy += 1; let store = store
        // Edits of one instance follow each other: each starts from the number the last one made.
        let first = bodies[n].number
        smithy.async { [self] in let from = done.withLock { finished.last { $0.id == id }?.number } ?? chain[id] ?? first, r = store.edit(from, mine); chain[id] = r.number; done.withLock { finished.append((id, r.number, r.low, r.high)) } } }
    private nonisolated(unsafe) var chain: [InstanceID: Int] = [:] // touched only on `smithy`
    /// Wait for damage in progress. For tests and still pictures.
    func finishEdits() { smithy.sync {} }
    private func collect() { let list = done.withLock { defer { finished = [] }; return finished }
        for f in list { guard let n = index[f.id] else { store.release(f.number); continue }; let old = bodies[n]
            bodies[n].number = f.number; bodies[n].damaged = true; bodies[n].busy -= 1; changes.bodies = true; bodies[n].shown = -1; if old.damaged, old.number != f.number { release(old.number) }
            if !(f.low.x > f.high.x), !bodies[n].moving { changes.traced.append(Self.place(bodies[n].instance, f.low, f.high)) } }
        if !list.isEmpty { smithy.async { [self] in for f in list where chain[f.id] == f.number { chain[f.id] = nil } } } }

    // MARK: Time
    /// The lowest ground a body's shadow can fall on: followed downhill for as long as falling further takes it lower.
    func floor(under e: Extent, _ lean: SIMD2<Float>) -> Float { let foot = (e.low.xy + e.high.xy) / 2, step = max(terrain.cell, e.high.x - e.low.x, 1), length = simd_length(lean); var low = min(e.low.z, terrain.height(foot)?.x ?? e.low.z)
        guard length > 0 else { return low - 2 }; let way = lean / length; var d: Float = 0
        while d < (e.high.z - low) * length + step { d += step; guard let g = terrain.height(foot + way * d) else { break }; low = min(low, g.x) }
        return max(low, terrain.lowest) - 2 }
    /// Carry movers along and take in finished damage. Call once per frame, before drawing.
    func step(to time: Double) { now = time; frame += 1; collect()
        for n in bodies.indices where bodies[n].moving && bodies[n].duration > 0 { changes.bodies = true; let b = bodies[n], u = Float(min(1, max(0, (time - b.start) / b.duration))), p = b.from + (b.to - b.from) * u, d = (p - b.instance.position) * texels
            bodies[n].instance.position = u == 1 ? b.to : p; bodies[n].box.low += d; bodies[n].box.high += d; if u == 1 { bodies[n].duration = 0; bodies[n].settledAt = time; measure(n) }
            let s = b.slot; slots[s].pivot = SIMD4(bodies[n].instance.position * texels, b.instance.scale); slots[s].low = SIMD4(bodies[n].box.low, 0); slots[s].high = SIMD4(bodies[n].box.high, slots[s].high.w); if u == 1 { write(n) } } }
    /// Movers that have stood still long enough to join the kept surface.
    func resting(_ patience: Double) -> [Int] { bodies.indices.filter { bodies[$0].moving && !bodies[$0].listed && bodies[$0].duration == 0 && now - bodies[$0].settledAt >= patience } }
    func beginLists() -> Int { listsBegun += 1; return listsBegun }
    /// New lists are in use. Their joining bodies may become part of the kept surface (`join`), unless they moved on meanwhile: then the slot those lists name is given up.
    func settle(_ joining: [Int: Double], lists: Int) { listsInUse = lists; guard !joining.isEmpty else { return }; changes.bodies = true
        for n in bodies.indices where bodies[n].moving { guard let since = joining[bodies[n].slot] else { continue }
            if bodies[n].duration == 0, bodies[n].settledAt == since { bodies[n].listed = true }
            else { let old = bodies[n].slot; retire(old); litAt[old] = nil; bodies[n].slot = takeSlot(); write(n) } } }
    /// Bodies the lists hold that still have to join the kept surface.
    var joining: [Int] { bodies.indices.filter { bodies[$0].listed } }
    /// From now on this body is seen only in the kept surface: its tiles must be traced in this very frame, or it would be missing.
    func join(_ n: Int) { bodies[n].listed = false; bodies[n].moving = false; changes.bodies = true }
    /// Choose levels and take what the store has. Changed pictures are marked for tracing.
    /// When the wanted set does not fit, the smaller half of whoever is still finest steps one coarser, so neighbours stay within a level and nobody is left on the stand-in while a middle level would fit.
    /// The plan is worked out on its own queue, because asking the store what fits takes milliseconds. Until it arrives the last one holds.
    private struct Plan: Sendable { var asked: [UInt8] = [], levels: [UInt8] = [], tight = false, at: UInt64 = 0 }
    private var plan = Plan(), planning = false
    private let planner = DispatchQueue(label: "voxel.levels", qos: .userInitiated), handover = NSLock()
    private nonisolated(unsafe) var made: Plan?
    /// The levels on screen may still change because of a plan on its way. With room to spare a plan changes nothing.
    var isPlanning: Bool { planning && plan.tight }
    /// Has a new plan arrived since the last call to `show`?
    func hasPlan() -> Bool { guard planning else { return false }; return handover.withLock { made != nil } }
    private static let any: UInt8 = 255
    private func fit(_ asked: [UInt8], _ area: [Float]) { planning = true; let store = Unchecked(store), figures = figures; plannedWith = figures
        planner.async { [self] in var want = [Int: Int](); for (n, l) in asked.enumerated() where l != Self.any { want[n] = Int(l) }
            for n in figures where want[n] == nil { want[n] = 0 }; let fixed = Set(figures)
            var spins = 0
            // Half of whoever is still at the finest level, the smaller half, steps one coarser. Neighbours stay within one level of each other, and a small model is never sent to the stand-in while a large one is still at the finest.
            while spins < 64, store.value.fill(want) > 0.9 {
                spins += 1; let finest = want.lazy.filter { !fixed.contains($0.key) }.map(\.value).min() ?? 5; if finest >= 5 { break }
                var at = want.compactMap { (num, w) -> (Int, Float)? in w == finest && !fixed.contains(num) ? (num, area[num]) : nil }
                at.sort { ($0.1, $0.0) < ($1.1, $1.0) }; let n = max(1, at.count / 2)
                for i in 0..<n { want[at[i].0] = finest + 1 } }
            var levels = asked; for (n, l) in want where n < levels.count { levels[n] = UInt8(l) }
            handover.withLock { made = Plan(asked: asked, levels: levels, tight: spins > 0, at: DispatchTime.now().uptimeNanoseconds) } } }
    /// Bodies whose level is still to be looked up. Until then they keep the bricks they have.
    private(set) var due = 0
    /// Ask for every body's level anew. The answers are taken by `take`. `all`: the store or the bodies have changed, so nobody's last answer holds; otherwise only those are due who want another level, or never got theirs.
    /// `waits`: hold on for the plan, so that the same scene always gives the same picture.
    func choose(_ level: (Extent, Float) -> Int, all: Bool, waits: Bool) {
        if planning, let p = handover.withLock({ defer { made = nil }; return made }) { plan = p; planning = false }
        // In place: a copy of a body costs more than its level.
        let (asked, area) = bodies.withUnsafeBufferPointer { b in var most = 0; for n in b.indices { most = max(most, b[n].number) }
            var asked = [UInt8](repeating: Self.any, count: most + 1), area = [Float](repeating: 0, count: most + 1)
            for n in b.indices { let r = b[n].box.projected, k = b[n].number; asked[k] = min(asked[k], UInt8(level(b[n].box, b[n].instance.scale))); area[k] = max(area[k], max(0, r.high.x - r.low.x) * max(0, r.high.y - r.low.y)) }
            return (asked, area) }
        // The plan depends only on what is asked for, and slowly on what has been built since.
        let age = Double(DispatchTime.now().uptimeNanoseconds - plan.at) / 1e9
        if !planning, store.load > 0.6 || plan.tight, waits || age > 0.25, asked != plan.asked || figures != plannedWith || age > 0.5 && store.version != plannedFor { plannedFor = store.version; fit(asked, area) }
        if waits, planning { planner.sync {}; if let p = handover.withLock({ defer { made = nil }; return made }) { plan = p; planning = false } }
        due = bodies.withUnsafeMutableBufferPointer { b in var count = 0
            for n in b.indices { if !b[n].due { b[n].due = all || b[n].veiled || b[n].shown != b[n].wanted || b[n].wanted != within(UInt8(level(b[n].box, b[n].instance.scale)), b[n].number) }; if b[n].due || b[n].shown < 0 { count += 1 } }
            return count } }
    private func within(_ want: UInt8, _ k: Int) -> Int { Int(plan.tight && k < plan.levels.count && plan.levels[k] != Self.any ? max(want, plan.levels[k]) : want) }
    private var plannedFor = -1, plannedWith: [Int] = []
    /// Models of the people on screen. They are few and small, and dyed, which only the finest level can be: they never make way.
    var figures: [Int] = []
    var opening = false
    /// Look up the levels that are due, and those of bodies that came or changed since: new ones first, then from the middle outwards, for as long as `share` lasts.
    func take(_ level: (Extent, Float) -> Int, _ focus: Focus, _ share: Share) {
        var who = bodies.indices.filter { bodies[$0].due || bodies[$0].shown < 0 }; due = who.count; guard due > 0 else { return }
        if !share.isEndless, who.count > 256 { let fresh = who.filter { bodies[$0].shown < 0 }, rest = who.filter { bodies[$0].shown >= 0 }; who = fresh + focus.order(rest.lazy.map { self.bodies[$0].box }).map { rest[$0] } }
        var at = 0; while at < who.count { let some = who[at..<min(who.count, at + 256)], asked = some.map { (number: bodies[$0].number, level: within(UInt8(level(bodies[$0].box, bodies[$0].instance.scale)), bodies[$0].number)) }
            guard let found = store.resolve(asked) else { return } // a loader is at it: next frame
            for (n, (want, r)) in zip(some, zip(asked, found)) { bodies[n].wanted = want.level; bodies[n].due = false
                if opening || bodies[n].veiled { bodies[n].veiled = r.building; if r.building { bodies[n].shown = want.level; bodies[n].record = 0; slots[bodies[n].slot].high.w = 0; continue } }
                if r.record != bodies[n].record || r.level != bodies[n].shown { bodies[n].record = r.record; bodies[n].shown = r.level; slots[bodies[n].slot].high.w = bodies[n].instance.opacity > 0 ? Float(r.record) : 0
                    if !bodies[n].moving { changes.traced.append(bodies[n].box) } } }
            at += some.count; due = who.count - at; if share.isSpent { return } } }
}
/// A store answers from any thread, which its protocol does not say.
private struct Unchecked<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

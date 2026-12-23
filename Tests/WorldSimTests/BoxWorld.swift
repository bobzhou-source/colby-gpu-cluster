import Foundation
import VoxelEngine
import WorldSim
import simd

/// A synthetic city that answers `Solids` until the engine's bricks do. 200 x 250 units, z = 0 at street level.
///
///     y 0...98 south town | 98...152 bay with three islands, a sloping bank on both shores | 152...250 north town
///
/// The two towns meet only at the bridge, x 77...83. Not safe to edit while another thread asks.
final class BoxWorld: Solids, @unchecked Sendable {
    /// `part` names the authored box a piece was cut from.
    struct Block: Equatable { var low, high: SIMD3<Float>, material: Material, instance: InstanceID, part = -1 }

    static let low = SIMD2<Float>(0, 0), high = SIMD2<Float>(200, 250)
    static let waterLevel: Float = -0.25, bayFloor: Float = -2
    static let bridge = (low: SIMD2<Float>(77, 97), high: SIMD2<Float>(83, 153))
    static let bridgeID: InstanceID = 1000, twoStoreyID: InstanceID = 7
    static let upperFloor: Float = 1.6

    private(set) var boxes: [Block] = []
    private(set) var revision: UInt64 = 0
    /// Outer bounds of the 40 blocks, in instance order 0..<40.
    private(set) var plots: [(low: SIMD3<Float>, high: SIMD3<Float>)] = []
    private var authored: [Block] = []
    private var log: [(revision: UInt64, low: SIMD3<Float>, high: SIMD3<Float>)] = []

    // Boxes by square bucket, as one flat list with offsets.
    private let bucket: Float, columns, rows: Int
    private var starts: [Int32] = [], members: [Block] = []

    /// `open` leaves out every building: bare land on both shores, for scenes that bring their own walls.
    /// Without `joins` the pieces of a cut stay as they fall: the same city, slower with every hole.
    init(open: Bool = false, joins: Bool = true, bucket: Float = 0.5) {
        self.joins = joins; self.bucket = bucket; columns = Int((Self.high.x / bucket).rounded(.up)); rows = Int((Self.high.y / bucket).rounded(.up))
        if !open { build() }
        for k in boxes.indices { boxes[k].part = k }
        authored = boxes; index()
    }
    private let joins: Bool

    // MARK: Layout

    private func add(_ x: ClosedRange<Float>, _ y: ClosedRange<Float>, _ z: ClosedRange<Float>, _ m: Material, _ id: InstanceID) {
        boxes.append(Block(low: [x.lowerBound, y.lowerBound, z.lowerBound], high: [x.upperBound, y.upperBound, z.upperBound], material: m, instance: id))
    }

    /// Four walls with doorways in the two long sides.
    private func hall(_ x: ClosedRange<Float>, _ y: ClosedRange<Float>, height: Float, doors: [Float], id: InstanceID) {
        let t: Float = 0.4, door: Float = 1.8, lintel: Float = 1.3
        add(x.lowerBound...(x.lowerBound + t), y, -1...height, .stone, id)
        add((x.upperBound - t)...x.upperBound, y, -1...height, .stone, id)
        for wall in [y.lowerBound...(y.lowerBound + t), (y.upperBound - t)...y.upperBound] {
            var from = x.lowerBound
            for d in doors {
                add(from...(d - door / 2), wall, -1...height, .stone, id)
                add((d - door / 2)...(d + door / 2), wall, lintel...height, .wood, id)
                from = d + door / 2
            }
            add(from...x.upperBound, wall, -1...height, .stone, id)
        }
    }

    private func build() {
        let xs: [ClosedRange<Float>] = [5...38, 42...77, 83...117, 122...155, 161...195]
        let south: [ClosedRange<Float>] = [4...21, 25...43, 48...66, 71...90]
        let ys = south + south.map { (250 - $0.upperBound)...(250 - $0.lowerBound) }
        for (r, y) in ys.enumerated() { for (c, x) in xs.enumerated() {
            let id = InstanceID(r * 5 + c), n = r * 5 + c
            let h = 3 + Float((n * 7) % 11) * 0.8, w = x.upperBound - x.lowerBound, d = y.upperBound - y.lowerBound
            plots.append(([x.lowerBound, y.lowerBound, 0], [x.upperBound, y.upperBound, h]))
            if id == Self.twoStoreyID { plots[n].high.z = 4; twoStorey(x, y, id); continue }
            switch (n * 5 + r) % 6 {
            case 0: add(x, y, -1...h, .stone, id)
            case 1:     // Two buildings and an alley.
                let cut = x.lowerBound + w * (n % 2 == 0 ? 0.38 : 0.6)
                add(x.lowerBound...(cut - 1.5), y, -1...h, .stone, id); add((cut + 1.5)...x.upperBound, y, -1...(h + 1.5), .slate, id)
            case 2:     // A court open to the street.
                add(x, y.lowerBound...(y.lowerBound + d * 0.4), -1...h, .stone, id)
                add(x.lowerBound...(x.lowerBound + 9), (y.lowerBound + d * 0.4)...y.upperBound, -1...h, .stone, id)
                add((x.upperBound - 9)...x.upperBound, (y.lowerBound + d * 0.4)...y.upperBound, -1...h, .stone, id)
            case 3:     // A hall one can walk through.
                hall(x, y, height: 2.6, doors: [x.lowerBound + w * 0.3, x.lowerBound + w * 0.7], id: id)
                add((x.lowerBound + w * 0.45)...(x.lowerBound + w * 0.55), (y.lowerBound + 5)...(y.upperBound - 5), -1...2.6, .wood, id)
            case 4:     // A tower on a square.
                let m = SIMD2(x.lowerBound + w * 0.5, y.lowerBound + d * 0.5)
                add((m.x - 9)...(m.x + 9), (m.y - 4.5)...(m.y + 4.5), -1...(h + 4), .glass, id)
                add((x.lowerBound + 2)...(x.lowerBound + 4), (m.y - 1)...(m.y + 1), -1...1, .foliage, id)
                add((x.upperBound - 4)...(x.upperBound - 2), (m.y - 1)...(m.y + 1), -1...1, .foliage, id)
            default:    // Three houses with passages, the middle one set back.
                let a = x.lowerBound + w / 3, b = x.lowerBound + w * 2 / 3
                add(x.lowerBound...(a - 1.2), y, -1...h, .stone, id)
                add((a + 1.2)...(b - 1.2), (y.lowerBound + 4)...(y.upperBound - 3), -1...(h - 1), .wood, id)
                add((b + 1.2)...x.upperBound, y, -1...(h + 1), .slate, id)
            }
        } }
        // Islands; the last one is a low flat rock.
        add(20...38, 112...130, -3...0.2, .meadow, 1001); add(118...142, 118...136, -3...0.4, .meadow, 1002); add(165...174, 108...117, -3...0, .stone, 1003)
        add(126...132, 124...130, 0.4...5, .stone, 1002)
        // The bridge rises half a unit in steps low enough to walk, with parapets.
        let b = Self.bridge, span: Float = 56 / 14
        for i in 0..<14 {
            let up = 0.08 * Float(min(i, 13 - i, 6)), y0 = b.low.y + Float(i) * span
            add(b.low.x...b.high.x, y0...(y0 + span), (up - 0.5)...up, .hardscape, Self.bridgeID)
        }
        add(b.low.x...(b.low.x + 0.3), b.low.y...b.high.y, -0.5...1.4, .stone, Self.bridgeID)
        add((b.high.x - 0.3)...b.high.x, b.low.y...b.high.y, -0.5...1.4, .stone, Self.bridgeID)
    }

    /// Two rooms above each other, a stair of nine 0.18 steps along the west wall, and an opening above it.
    private func twoStorey(_ x: ClosedRange<Float>, _ y: ClosedRange<Float>, _ id: InstanceID) {
        hall(x, y, height: 4, doors: [x.lowerBound + 12, x.upperBound - 8], id: id)
        let top = Self.upperFloor, sx = x.lowerBound + 0.4, sy = y.lowerBound + 3, tread: Float = 0.7
        for i in 0..<9 { let z = top * Float(i + 1) / 9
            add(sx...(sx + 2.4), (sy + Float(i) * tread)...(sy + Float(i + 1) * tread), -1...z, .wood, id) }
        let end = sy + 9 * tread
        add((sx + 2.4)...(x.upperBound - 0.4), (y.lowerBound + 0.4)...(y.upperBound - 0.4), (top - 0.2)...top, .wood, id)
        add(sx...(sx + 2.4), end...(y.upperBound - 0.4), (top - 0.2)...top, .wood, id)
        // A rail beside the opening.
        add((sx + 2.4)...(sx + 2.6), (y.lowerBound + 0.4)...end, top...(top + 0.7), .wood, id)
    }

    // MARK: Edits

    func apply(_ edit: Edit, to id: InstanceID) {
        switch edit {
        case let .box(low, high, _):
            let parts = parts(low, high, id); carve(low, high, id); join(parts); note(low, high)
        case let .sphere(c, r, _):      // Six slabs, as a brick world would step it.
            let parts = parts(c - r, c + r, id)
            for i in 0..<6 {
                let z0 = -r + Float(i) * r / 3, mid = z0 + r / 6, w = (r * r - mid * mid).squareRoot() * 0.89
                carve([c.x - w, c.y - w, c.z + z0], [c.x + w, c.y + w, c.z + z0 + r / 3], id)
            }
            join(parts); note(c - r, c + r)
        case let .restore(fraction):
            let whole = authored.filter { $0.instance == id }.sorted { ($0.low.z, $0.low.x, $0.low.y) < ($1.low.z, $1.low.x, $1.low.y) }
            guard !whole.isEmpty else { return }
            let back = whole.prefix(Int((Float(whole.count) * min(1, max(0, fraction))).rounded(.up)))
            let kept = boxes.filter { b in b.instance == id && !back.contains { all(b.low .>= $0.low) && all(b.high .<= $0.high) } }
            boxes.removeAll { $0.instance == id }; boxes += back; boxes += kept
            note(whole.reduce(whole[0].low) { simd_min($0, $1.low) }, whole.reduce(whole[0].high) { simd_max($0, $1.high) })
        }
        index()
    }

    /// Put a new box in the world, such as a barricade.
    func place(low: SIMD3<Float>, high: SIMD3<Float>, material: Material, instance: InstanceID) {
        let b = Block(low: low, high: high, material: material, instance: instance, part: authored.count)
        boxes.append(b); authored.append(b); note(low, high); index()
    }

    func dirty(since r: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)] { log.filter { $0.revision > r }.map { ($0.low, $0.high) } }

    private func note(_ low: SIMD3<Float>, _ high: SIMD3<Float>) { revision += 1; log.append((revision, low, high)) }

    private func carve(_ low: SIMD3<Float>, _ high: SIMD3<Float>, _ id: InstanceID) {
        var out: [Block] = []; out.reserveCapacity(boxes.count + 8)
        for b in boxes {
            guard b.instance == id, all(b.low .< high), all(b.high .> low) else { out.append(b); continue }
            var rest = b
            for a in [2, 0, 1] {
                if rest.low[a] < low[a] { var p = rest; p.high[a] = low[a]; out.append(p); rest.low[a] = low[a] }
                if rest.high[a] > high[a] { var p = rest; p.low[a] = high[a]; out.append(p); rest.high[a] = high[a] }
            }
        }
        boxes = out
    }

    /// The authored boxes that a cut there goes into.
    private func parts(_ low: SIMD3<Float>, _ high: SIMD3<Float>, _ id: InstanceID) -> Set<Int> {
        joins ? Set(boxes.lazy.filter { $0.instance == id && all($0.low .< high) && all($0.high .> low) }.map(\.part)) : []
    }

    /// Pieces of one authored box that share a whole face become one again. The solid stays what it was; sorted, so every run agrees.
    private func join(_ parts: Set<Int>) {
        guard !parts.isEmpty else { return }
        var mine = boxes.filter { parts.contains($0.part) }, before = 0
        boxes.removeAll { parts.contains($0.part) }
        repeat {
            before = mine.count
            for a in [2, 0, 1] {
                let o = (a + 1) % 3, q = (a + 2) % 3
                mine.sort { ($0.part, $0.low[o], $0.high[o], $0.low[q], $0.high[q], $0.low[a]) < ($1.part, $1.low[o], $1.high[o], $1.low[q], $1.high[q], $1.low[a]) }
                var out: [Block] = []; out.reserveCapacity(mine.count)
                for b in mine {
                    if let l = out.last, l.part == b.part, l.low[o] == b.low[o], l.high[o] == b.high[o], l.low[q] == b.low[q], l.high[q] == b.high[q], l.high[a] == b.low[a] {
                        out[out.count - 1].high[a] = b.high[a]
                    } else { out.append(b) }
                }
                mine = out
            }
        } while mine.count < before
        boxes += mine
    }

    private func index() {
        var count = [Int32](repeating: 0, count: columns * rows + 1)
        func each(_ b: Block, _ f: (Int) -> Void) {
            let (x0, y0) = cell(b.low.x, b.low.y), (x1, y1) = cell(b.high.x, b.high.y)
            for y in y0...y1 { for x in x0...x1 { f(y * columns + x) } }
        }
        for b in boxes { each(b) { count[$0 + 1] += 1 } }
        for i in 1..<count.count { count[i] += count[i - 1] }
        starts = count; members = Array(repeating: Block(low: .zero, high: .zero, material: .meadow, instance: 0), count: Int(count.last!))
        for b in boxes { each(b) { members[Int(count[$0])] = b; count[$0] += 1 } }
    }

    private func cell(_ x: Float, _ y: Float) -> (Int, Int) {
        (min(columns - 1, max(0, Int((x / bucket).rounded(.down)))), min(rows - 1, max(0, Int((y / bucket).rounded(.down)))))
    }

    @inline(__always) private func near(_ low: SIMD2<Float>, _ high: SIMD2<Float>, _ f: (Block) -> Void) {
        let (x0, y0) = cell(low.x, low.y), (x1, y1) = cell(high.x, high.y)
        for y in y0...y1 { for x in x0...x1 {
            let c = y * columns + x
            for i in Int(starts[c])..<Int(starts[c + 1]) { f(members[i]) }
        } }
    }

    // MARK: Questions

    /// Terrain: flat land, six units of bank down to the bay floor on both shores.
    static func ground(_ x: Float, _ y: Float) -> Float {
        guard x >= low.x, x <= high.x, y >= low.y, y <= high.y else { return -20 }
        return y < 125 ? -min(2, max(0, (y - 98) / 3)) : -min(2, max(0, (152 - y) / 3))
    }

    func isSolid(_ p: SIMD3<Float>) -> Bool {
        if p.z < Self.ground(p.x, p.y) { return true }
        var hit = false
        near([p.x, p.y], [p.x, p.y]) { if all(p .>= $0.low) && all(p .< $0.high) { hit = true } }
        return hit
    }

    /// Boxes own their low faces, so touching boxes leave no seam. Inside a solid the answer is `p.z` itself.
    func support(_ p: SIMD3<Float>) -> (z: Float, instance: InstanceID?) {
        var best = (z: min(p.z, Self.ground(p.x, p.y)), instance: InstanceID?.none)
        near([p.x, p.y], [p.x, p.y]) { b in
            if p.x >= b.low.x, p.x < b.high.x, p.y >= b.low.y, p.y < b.high.y, b.low.z <= p.z {
                let z = min(p.z, b.high.z); if z > best.z || (z == best.z && best.instance == nil) { best = (z, b.instance) } }
        }
        return best
    }

    func pick(_ point: CGPoint, camera: Camera) -> (tag: UInt32, position: SIMD3<Float>)? { nil }

    /// The height of the water's surface, or nil on dry ground.
    func water(at p: SIMD2<Float>) -> Float? {
        guard Self.ground(p.x, p.y) < Self.waterLevel, Self.ground(p.x, p.y) > -10 else { return nil }
        var dry = false
        near(p, p) { if p.x > $0.low.x, p.x < $0.high.x, p.y > $0.low.y, p.y < $0.high.y, $0.low.z < Self.waterLevel - 1, $0.high.z > Self.waterLevel { dry = true } }
        return dry ? nil : Self.waterLevel
    }

    func trace(from a: SIMD3<Float>, to b: SIMD3<Float>) -> (point: SIMD3<Float>, normal: SIMD3<Float>, material: Material, instance: InstanceID)? {
        let d = b - a
        var best: Float = .infinity, normal = SIMD3<Float>(0, 0, 1), material = Material.meadow, id = InstanceID.max
        near([min(a.x, b.x), min(a.y, b.y)], [max(a.x, b.x), max(a.y, b.y)]) { box in
            var t0: Float = 0, t1: Float = 1, axis = -1
            for i in 0..<3 {
                if d[i] == 0 { if a[i] < box.low[i] || a[i] >= box.high[i] { return }; continue }
                var u = (box.low[i] - a[i]) / d[i], v = (box.high[i] - a[i]) / d[i]
                if u > v { swap(&u, &v) }
                if u > t0 { t0 = u; axis = i }
                t1 = min(t1, v)
                if t0 >= t1 { return }
            }
            guard t0 < best else { return }
            best = t0; material = box.material; id = box.instance; normal = .zero
            if axis >= 0 { normal[axis] = d[axis] > 0 ? -1 : 1 } else { normal.z = 1 }
        }
        // Terrain: walk to the first sample below ground, then halve.
        let steps = max(1, Int(simd_length(d) * 4))
        if min(a.z, b.z) < 0 {
            for i in 0...steps { let t = Float(i) / Float(steps); if t >= best { break }
                let p = a + d * t
                guard p.z < Self.ground(p.x, p.y) else { continue }
                var lo = max(0, t - 1 / Float(steps)), hi = t
                for _ in 0..<12 { let m = (lo + hi) / 2, q = a + d * m; if q.z < Self.ground(q.x, q.y) { hi = m } else { lo = m } }
                if hi < best { best = hi; material = .meadow; id = .max
                    let q = a + d * hi, e: Float = 0.05
                    normal = simd_normalize([Self.ground(q.x - e, q.y) - Self.ground(q.x + e, q.y), Self.ground(q.x, q.y - e) - Self.ground(q.x, q.y + e), 2 * e]) }
                break
            }
        }
        return best <= 1 ? (a + d * best, normal, material, id) : nil
    }

    func depenetrate(_ foot: SIMD3<Float>, radius r: Float, height: Float) -> SIMD3<Float>? {
        let slack: Float = 0.001
        var p = foot, moved = false
        for _ in 0..<8 {
            var push = SIMD3<Float>.zero, depth: Float = 0
            let z0 = p.z + r, z1 = max(z0, p.z + height - r)
            near([p.x - r, p.y - r], [p.x + r, p.y + r]) { b in
                guard p.x + r > b.low.x, p.x - r < b.high.x, p.y + r > b.low.y, p.y - r < b.high.y, z1 + r > b.low.z, z0 - r < b.high.z else { return }
                let away = SIMD3(p.x - min(b.high.x, max(b.low.x, p.x)), p.y - min(b.high.y, max(b.low.y, p.y)),
                                 z0 > b.high.z ? z0 - b.high.z : (z1 < b.low.z ? z1 - b.low.z : 0))
                let l = simd_length(away)
                if l > 0 { if r - l > max(depth, slack) { depth = r - l; push = away / l * depth }; return }
                let exits = [p.x - b.low.x, b.high.x - p.x, p.y - b.low.y, b.high.y - p.y]
                let k = exits.indices.min { exits[$0] < exits[$1] }!, m = exits[k] + r
                if m > depth { depth = m; push = [k == 0 ? -m : (k == 1 ? m : 0), k == 2 ? -m : (k == 3 ? m : 0), 0] }
            }
            let g = Self.ground(p.x, p.y)
            if g > -10, p.z < g - slack, g - p.z > depth { depth = g - p.z; push = [0, 0, depth] }
            if depth <= 0 { break }
            p += push; moved = true
        }
        return moved ? p : nil
    }
}

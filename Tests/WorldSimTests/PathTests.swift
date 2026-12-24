import XCTest
import simd
import VoxelEngine
@testable import WorldSim

/// Boxes on flat ground, with a pool. Every answer is worked out from the boxes, one by one.
private final class Yard: Solids, @unchecked Sendable {
    struct Block { var low, high: SIMD3<Float> }
    var boxes: [Block] = [], pool: (low: SIMD2<Float>, high: SIMD2<Float>, bed: Float)?
    private(set) var revision: UInt64 = 0
    private var log: [(UInt64, SIMD3<Float>, SIMD3<Float>)] = []

    func ground(_ x: Float, _ y: Float) -> Float {
        guard let p = pool, x > p.low.x, x < p.high.x, y > p.low.y, y < p.high.y else { return 0 }
        return p.bed }
    func put(_ b: Block) { boxes.append(b); note(b) }
    func take(_ i: Int) { note(boxes.remove(at: i)) }
    private func note(_ b: Block) { revision += 1; log.append((revision, b.low, b.high)) }
    func dirty(since r: UInt64) -> [(low: SIMD3<Float>, high: SIMD3<Float>)] { log.filter { $0.0 > r }.map { ($0.1, $0.2) } }

    func isSolid(_ p: SIMD3<Float>) -> Bool { p.z < ground(p.x, p.y) || boxes.contains { all(p .>= $0.low) && all(p .< $0.high) } }
    func support(_ p: SIMD3<Float>) -> (z: Float, instance: InstanceID?) {
        var z = min(p.z, ground(p.x, p.y))
        for b in boxes where p.x >= b.low.x && p.x < b.high.x && p.y >= b.low.y && p.y < b.high.y && b.low.z <= p.z { z = max(z, min(p.z, b.high.z)) }
        return (z, nil)
    }
    func pick(_ point: CGPoint, camera: Camera) -> (tag: UInt32, position: SIMD3<Float>)? { nil }
    func water(at p: SIMD2<Float>) -> Float? { ground(p.x, p.y) < 0 ? -0.1 : nil }
    /// Only ever asked straight up here.
    func trace(from a: SIMD3<Float>, to b: SIMD3<Float>) -> (point: SIMD3<Float>, normal: SIMD3<Float>, material: Material, instance: InstanceID)? {
        var z = b.z, hit = false
        for x in boxes where a.x >= x.low.x && a.x < x.high.x && a.y >= x.low.y && a.y < x.high.y && x.low.z >= a.z && x.low.z <= z { z = x.low.z; hit = true }
        return hit ? ([a.x, a.y, z], [0, 0, -1], .stone, 0) : nil
    }
    func depenetrate(_ foot: SIMD3<Float>, radius: Float, height: Float) -> SIMD3<Float>? { free(foot, radius, height, slack: 0.001) ? nil : foot }

    /// Is a standing capsule clear of every box and of the ground?
    func free(_ foot: SIMD3<Float>, _ r: Float, _ h: Float, slack: Float) -> Bool {
        if foot.z < ground(foot.x, foot.y) - slack { return false }
        let a = foot.z + r, b = max(a, foot.z + h - r)
        return !boxes.contains { box in
            let dx = max(box.low.x - foot.x, 0, foot.x - box.high.x), dy = max(box.low.y - foot.y, 0, foot.y - box.high.y)
            let dz = max(box.low.z - b, 0, a - box.high.z)
            return dx * dx + dy * dy + dz * dz < (r - slack) * (r - slack)
        }
    }
}

private struct Dice { var state: UInt64
    mutating func next() -> UInt64 { state = Keyed.mix(state); return state }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func pick(_ r: ClosedRange<Float>) -> Float { r.lowerBound + (r.upperBound - r.lowerBound) * Keyed.unit(next()) } }

/// Counts every allocation of the process through the system's own logging hook.
private nonisolated(unsafe) var counted = 0
private func hook(_ on: Bool) {
    typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    let slot = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")!.assumingMemoryBound(to: Logger?.self)
    slot.pointee = on ? { kind, _, _, _, _, _ in if kind & 2 != 0 { counted += 1 } } : nil
}

final class PathTests: XCTestCase {
    private static let spots: [[SIMD3<Float>]] = (0..<7).map { [[Float(60 + $0), 199, 0]] }
    private static let side: Float = 16

    private static func box(_ dice: inout Dice) -> Yard.Block {
        let x = dice.pick(0...side), y = dice.pick(0...side)
        // Kerbs, crates, walls, and slabs one can walk on and under.
        let shape = dice.below(5), long = dice.pick(3...11), thin = dice.pick(0.3...0.9)
        let across = dice.below(2) == 0, span = shape == 0 ? SIMD2(long, long * 0.6) : (across ? SIMD2(long, thin) : SIMD2(thin, long))
        switch shape {
        case 0: let z = dice.pick(0.05...0.28); return .init(low: [x, y, -1], high: [x + span.x, y + span.y, z])
        case 1: let z = dice.pick(0.9...1.6); return .init(low: [x, y, z - 0.2], high: [x + long, y + dice.pick(1.5...4), z])
        case 2: let w = dice.pick(0.5...2); return .init(low: [x, y, -1], high: [x + w, y + w, dice.pick(0.3...1.4)])
        default: return .init(low: [x, y, -1], high: [x + span.x, y + span.y, dice.pick(0.8...3)])
        }
    }
    private static func yard(_ seed: Int, boxes: ClosedRange<Int> = 6...22) -> Yard {
        var dice = Dice(state: UInt64(seed) &* 7919 &+ 13)
        let y = Yard()
        if seed % 3 == 0 { let a = dice.pick(1...9), b = dice.pick(1...9)
            y.pool = ([a, b], [a + dice.pick(2...6), b + dice.pick(2...6)], [-0.3, -0.45, -1.2][dice.below(3)]) }
        if seed % 4 == 1 { // A stair to a deck.
            let x = dice.pick(1...8), v = dice.pick(1...5)
            for i in 0..<6 { y.boxes.append(.init(low: [x, v + Float(i) * 0.7, -1], high: [x + 1.6, v + Float(i + 1) * 0.7, 0.22 * Float(i + 1)])) }
            y.boxes.append(.init(low: [x, v + 4.2, 1.1], high: [x + 6, v + 8, 1.32]))
        }
        for _ in 0..<(boxes.lowerBound + dice.below(boxes.count)) { y.boxes.append(box(&dice)) }
        return y
    }
    private static func surface(_ y: any Solids, low: SIMD3<Float> = [0, 0, -2], high: SIMD3<Float> = [side, side, 6]) -> Surface {
        let s = Surface(low: low, high: high); s.rebuildAll(y); return s }

    // MARK: Brute force

    /// The rules of the surface written a second time, straight from the boxes, with a plain flood over all of it.
    private struct Brute {
        struct Place { var x, y: Int, z: Float, stand: SIMD2<Float>, wide: Bool }
        var places: [Place] = [], at: [[Int]], ways: [[Int]] = [], patch: [Int] = []
        let n = Int(side * 2)

        static func floors(_ y: Yard, _ p: SIMD2<Float>) -> [(z: Float, roof: Float)] {
            // Spans of solid in this column, merged; floors are their tops with half a unit of air above.
            var spans = [(Float(-50), y.ground(p.x, p.y))]
            spans += y.boxes.filter { p.x >= $0.low.x && p.x < $0.high.x && p.y >= $0.low.y && p.y < $0.high.y }.map { ($0.low.z, $0.high.z) }
            spans.sort { $0.0 < $1.0 }
            var merged: [(Float, Float)] = []
            for s in spans { if let l = merged.last, s.0 - l.1 < 0.5 { merged[merged.count - 1].1 = max(l.1, s.1) } else { merged.append(s) } }
            // Heights count to 1/64 unit, as everything the simulation stores.
            return merged.indices.map { ((merged[$0].1 * 64).rounded() / 64, $0 + 1 < merged.count ? (merged[$0 + 1].0 * 64).rounded(.down) / 64 : 500) }
        }

        init(_ y: Yard, _ size: SizeClass) {
            let rule: BodyRule = [.person, .vehicle, .giant][Int(size.rawValue)], n = n
            at = Array(repeating: [], count: n * n)
            func fits(_ p: SIMD2<Float>, _ z: Float) -> Bool { y.free([p.x, p.y, z + rule.over], rule.radius, max(0.1, rule.height - rule.over), slack: 0.001) }
            func middle(_ i: Int, _ j: Int) -> SIMD2<Float> { let x = Float(i) + 0.5, y = Float(j) + 0.5; return SIMD2(x / 2, y / 2) }
            var columns: [[(z: Float, roof: Float)]] = []
            for j in 0..<n { for i in 0..<n { columns.append(Self.floors(y, middle(i, j))) } }
            var shifts: [SIMD2<Float>] = []
            for j in -2...2 { for i in -2...2 where i != 0 || j != 0 { shifts.append(SIMD2(Float(i) * Surface.shiftStep, Float(j) * Surface.shiftStep)) } }
            shifts.sort { a, b in
                let u = simd_length_squared(a), v = simd_length_squared(b)
                return u != v ? u < v : (a.y != b.y ? a.y < b.y : a.x < b.x) }
            for j in 0..<n { for i in 0..<n {
                let p = middle(i, j), all = columns[j * n + i]
                for (z, roof) in all where size == .giant || roof - z >= 0.5 {
                    let wet = max(0, (y.water(at: p) ?? -500) - z)
                    guard roof - z >= rule.height, (wet * 16).rounded(.up) <= rule.wade * 16 else { continue }
                    var stand: SIMD2<Float>?
                    if size == .giant {
                        var ok = true
                        for b in -5...5 { for a in -5...5 where Float(a * a + b * b) <= rule.radius * rule.radius * 4 {
                            let u = i + a, v = j + b
                            if u < 0 || v < 0 || u >= n || v >= n || !columns[v * n + u].contains(where: { $0.z <= z + rule.over && $0.roof >= z + rule.height }) { ok = false }
                        } }
                        if ok { stand = p }
                    } else if fits(p, z) { stand = p } else if size == .person {
                        for q in shifts.map({ p + $0 }) where stand == nil && fits(q, z) {
                            if abs(y.support([q.x, q.y, z + rule.over]).z - z) <= Surface.level { stand = q } }
                    }
                    if let stand { at[j * n + i].append(places.count); places.append(Place(x: i, y: j, z: z, stand: stand, wide: false)) }
                }
            } }
            ways = Array(repeating: [], count: places.count); patch = Array(repeating: -1, count: places.count)
            func facing(_ k: Int, _ column: Int) -> Float? {
                let own = places[k].z
                return columns[column].filter { $0.roof - $0.z >= (size == .giant ? rule.height : 0.5) }.map(\.z).min { abs($0 - own) < abs($1 - own) } }
            for k in places.indices { let a = places[k]
                for (u, v) in [(a.x + 1, a.y), (a.x, a.y + 1)] where u < n && v < n {
                    for m in at[v * n + u] { let b = places[m]
                        guard facing(k, v * n + u) == b.z, facing(m, a.y * n + a.x) == a.z, abs(a.z - b.z) <= rule.step else { continue }
                        let z = max(a.z, b.z)
                        if size != .giant, !stride(from: 0.125, to: 1, by: 0.125).allSatisfy({ (t: Float) in
                            let q = a.stand + (b.stand - a.stand) * t, ground = y.support([q.x, q.y, z + 0.3]).z
                            return fits(q, ground) && ground >= z - rule.step - 0.02 && ground <= min(a.z, b.z) + rule.step + 0.02 }) { continue }
                        ways[k].append(m); ways[m].append(k)
                    } } }
            for k in places.indices where patch[k] < 0 {
                var open = [k]; patch[k] = k
                while let x = open.popLast() { for m in ways[x] where patch[m] < 0 { patch[m] = k; open.append(m) } }
            }
        }
    }

    func testARouteExistsExactlyWhenBruteForceFindsOne() {
        var pairs = 0, linked = 0, wrong = 0, places = [0, 0, 0]
        for seed in 0..<1000 {
            let y = Self.yard(seed), s = Self.surface(y), portals = Portals(surface: s)
            for size in SizeClass.allCases {
                let b = Brute(y, size); places[Int(size.rawValue)] += b.places.count
                let nodes = b.places.map { p in (0..<4).map { s.node(p.x, p.y, rank: $0) }.first { $0 >= 0 && abs(Float(s.floor[$0]) / 64 - p.z) < 0.02 } ?? -1 }
                XCTAssertEqual((0..<s.nodes).filter { s.floor[$0] != Surface.nothing && s.fits($0, size) }.count, b.places.count, "places, world \(seed) \(size)")
                // One number for one patch, both ways round: that settles every pair at once.
                var there: [Int32: Int] = [:], back: [Int: Int32] = [:]
                for (k, n) in nodes.enumerated() {
                    let i = portals.island(n, size)
                    if i < 0 || there[i, default: b.patch[k]] != b.patch[k] || back[b.patch[k], default: i] != i { wrong += 1 }
                    there[i] = b.patch[k]; back[b.patch[k]] = i
                }
                // And the route itself, for a few pairs.
                var dice = Dice(state: UInt64(seed)), out: [SIMD3<Float>] = []
                guard !nodes.isEmpty else { continue }
                for _ in 0..<4 {
                    let i = dice.below(nodes.count), j = dice.below(nodes.count)
                    guard nodes[i] >= 0, nodes[j] >= 0 else { continue }
                    let found = portals.route(from: s.position(of: nodes[i], size: size), to: s.position(of: nodes[j], size: size), size: size, into: &out)
                    pairs += 1; if found { linked += 1 }
                    XCTAssertEqual(found, b.patch[i] == b.patch[j], "world \(seed) \(size) \(i)-\(j)")
                }
            }
            if wrong > 0 { return XCTFail("world \(seed): \(wrong) places on the wrong island") }
        }
        print("PATHS brute force: 1000 worlds, places \(places), \(pairs) routes asked, \(linked) exist")
        XCTAssertGreaterThan(linked, pairs / 10); XCTAssertLessThan(linked, pairs * 9 / 10)
    }

    // MARK: Walking

    /// Walk by the field alone and touch nothing. A body here has no contact solver to help it.
    private func walk(_ y: Yard, _ f: Fields, _ goal: GoalID, _ size: SizeClass, from start: Int, _ deepest: inout Float) -> Bool {
        let rule: BodyRule = [.person, .vehicle, .giant][Int(size.rawValue)], stride: Float = size == .giant ? 0.1 : 0.05
        // The ground under the middle carries the body; only over a crack do the feet, a quarter of a unit across, hold it up.
        func ground(_ p: SIMD3<Float>) -> Float {
            let feet: [SIMD3<Float>] = [.zero, [0.12, 0, 0], [-0.12, 0, 0], [0, 0.12, 0], [0, -0.12, 0]]
            let under = y.support(p).z
            if under >= p.z - 2 * rule.over - 0.05 { return under }
            return feet.map { y.support(p + $0).z }.max()! }
        var p = f.surface.position(of: start, size: size)
        for _ in 0..<4000 {
            guard let h = f.heading(from: p, goal: goal, size: size) else { return false }
            if h == .zero { return f.distance(from: p, goal: goal, size: size) == 0 }
            p.x += h.x * stride; p.y += h.y * stride
            if size == .giant { // Too tall for the capsule test: he must stay on cells where his boots fit.
                let n = f.surface.own(p, size); if n < 0 { return false }
                p.z = Float(f.surface.floor[n]) / 64; continue }
            p.z = ground([p.x, p.y, p.z + rule.over + 0.05])
            var slack: Float = 0.001
            while slack < 0.2, !y.free([p.x, p.y, p.z + rule.over], rule.radius, rule.height - rule.over, slack: slack) { slack += 0.01 }
            deepest = max(deepest, slack - 0.001)
        }
        return false
    }

    /// The same for a route over portals, straight from corner to corner.
    private func follow(_ y: Yard, _ f: Fields, _ size: SizeClass, _ a: Int, _ b: Int, _ deepest: inout Float) -> Bool {
        let rule: BodyRule = [.person, .vehicle, .giant][Int(size.rawValue)], end = f.surface.position(of: b, size: size)
        var out: [SIMD3<Float>] = []
        guard f.portals.route(from: f.surface.position(of: a, size: size), to: end, size: size, into: &out), out.last == end else { return false }
        var p = out[0]
        for corner in out.dropFirst() {
            let from = SIMD2(p.x, p.y), to = SIMD2(corner.x, corner.y), steps = max(1, Int(simd_distance(from, to) / 0.05))
            for k in 1...steps {
                let q = from + (to - from) * (Float(k) / Float(steps)); p.x = q.x; p.y = q.y
                if size == .giant { let n = f.surface.own(p, size); if n < 0 { return false }; p.z = Float(f.surface.floor[n]) / 64; continue }
                let ground = y.support([p.x, p.y, p.z + rule.over + 0.05]).z
                if ground >= p.z - 2 * rule.over - 0.05 { p.z = ground }
                var slack: Float = 0.001
                while slack < 0.2, !y.free([p.x, p.y, p.z + rule.over], rule.radius, rule.height - rule.over, slack: slack) { slack += 0.01 }
                deepest = max(deepest, slack - 0.001)
            }
        }
        return true
    }

    func testEveryDirectionLeadsToTheGoalWithoutEnteringASolid() {
        var deepest: Float = 0, routeTouch: Float = 0, astray = 0, walks = 0, lost = 0, refused = 0
        for seed in 0..<250 {
            let y = Self.yard(seed), s = Self.surface(y), f = Fields(surface: s)
            var dice = Dice(state: UInt64(seed) &+ 99)
            for size in SizeClass.allCases {
                let nodes = (0..<s.nodes).filter { s.floor[$0] != Surface.nothing && s.fits($0, size) }
                guard nodes.count > 20 else { continue }
                let end = nodes[dice.below(nodes.count)], goal = f.goal([s.position(of: end, size: size)])
                f.prepare(goal, size); f.refresh(y, work: .max)
                for _ in 0..<12 {
                    let n = nodes[dice.below(nodes.count)], there = f.portals.island(n, size) == f.portals.island(end, size)
                    if there { walks += 1; if !walk(y, f, goal, size, from: n, &deepest) { lost += 1 }
                        if !follow(y, f, size, n, end, &routeTouch) { astray += 1 } }
                    else { refused += 1; XCTAssertNil(f.heading(from: s.position(of: n, size: size), goal: goal, size: size)) }
                }
            }
        }
        print("PATHS walks: \(walks) arrived but \(lost), \(refused) refused, deepest touch \(deepest); routes astray \(astray), deepest touch \(routeTouch)")
        XCTAssertEqual(astray, 0); XCTAssertLessThanOrEqual(routeTouch, 0.03)
        XCTAssertGreaterThan(walks, 2000); XCTAssertEqual(lost, 0); XCTAssertLessThanOrEqual(deepest, 0.03)
    }

    // MARK: Edits

    /// Same islands under any numbering.
    private func sameIslands(_ a: Fields, _ b: Fields) -> Bool {
        for size in SizeClass.allCases {
            var there: [Int32: Int32] = [:], back: [Int32: Int32] = [:]
            for y in 0..<a.surface.depth { for x in 0..<a.surface.width { for r in 0..<4 {
                let n = a.surface.node(x, y, rank: r); if n < 0 { break }
                let i = a.portals.island(n, size), j = b.portals.island(b.surface.node(x, y, rank: r), size)
                if there[i, default: j] != j || back[j, default: i] != i { return false }
                there[i] = j; back[j] = i
            } } }
        }
        return true
    }
    private func fieldDifference(_ a: Fields, _ g: GoalID, _ b: Fields, _ h: GoalID, _ size: SizeClass) -> String? {
        let u = a.ways(g, size), v = b.ways(h, size)
        for y in 0..<a.surface.depth { for x in 0..<a.surface.width { for r in 0..<4 {
            let n = a.surface.node(x, y, rank: r); if n < 0 { break }
            if u(n) != v(b.surface.node(x, y, rank: r)) { return "\(size) way at \(x),\(y),\(r): \(u(n)) for \(v(b.surface.node(x, y, rank: r)))" }
        } } }
        return nil
    }

    func testAnEditedWorldEqualsANewOne() {
        for seed in 0..<60 {
            let y = Self.yard(seed, boxes: 8...16), f = Fields(surface: Self.surface(y))
            var dice = Dice(state: UInt64(seed) &+ 5)
            let goals = (0..<2).map { _ in [SIMD3(dice.pick(1...15), dice.pick(1...15), 0)] }, ids = goals.map { f.goal($0) }
            for g in ids { for size in SizeClass.allCases { f.prepare(g, size) } }
            f.refresh(y, work: .max)
            for round in 0..<12 {
                for _ in 0...dice.below(3) { if dice.below(2) == 0, y.boxes.count > 4 { y.take(dice.below(y.boxes.count)) } else { y.put(Self.box(&dice)) } }
                // In crumbs, so the repair is cut at every stage.
                repeat { f.refresh(y, work: 97) } while !f.isSettled || y.revision != f.surface.revision
                let fresh = Fields(surface: Self.surface(y))
                if let d = f.surface.difference(from: fresh.surface) { return XCTFail("world \(seed) round \(round): \(d)") }
                XCTAssertTrue(sameIslands(f, fresh), "islands, world \(seed) round \(round)")
                for (k, points) in goals.enumerated() { let g = fresh.goal(points)
                    for size in SizeClass.allCases { fresh.prepare(g, size) }
                    fresh.refresh(y, work: .max)
                    for size in SizeClass.allCases { if let d = fault(fresh, g, size) ?? fault(f, ids[k], size) { return XCTFail("world \(seed) round \(round): \(d)") } }
                    for size in SizeClass.allCases { if let d = fieldDifference(f, ids[k], fresh, g, size) { return XCTFail("world \(seed) round \(round): \(d)") } } }
            }
        }
    }

    /// A deck over most of the yard is taken in over many small steps. Until the last one everybody reads the old ground whole.
    func testALargeChangeIsBoundedPerStepAndNeverSeenHalfDone() {
        let y = Self.yard(4), s = Self.surface(y), old = Self.surface(y), f = Fields(surface: s), goal = f.goal([[2, 2, 0]]), work = 2000
        for size in SizeClass.allCases { f.prepare(goal, size) }
        f.refresh(y, work: .max)
        y.put(.init(low: [1, 1, 2.2], high: [Self.side - 1, Self.side - 1, 2.4]))
        let fresh = Self.surface(y)
        XCTAssertNotNil(fresh.difference(from: old))
        var steps = 0, most = 0
        while s.isBehind(y), steps < 5000 {
            f.refresh(y, work: work); steps += 1
            if s.isBehind(y) { most = max(most, f.lastWork)
                if let d = s.difference(from: old) { return XCTFail("half done in step \(steps): \(d)") } }
        }
        print("PATHS a large change took \(steps) steps, at most \(most) for \(work)")
        XCTAssertGreaterThan(steps, 5)
        // A step may finish the row of 16 cells it is in. The dearest cell tries 24 places twice.
        XCTAssertLessThan(most, work + 16 * 60 * Surface.question)
        XCTAssertNil(s.difference(from: fresh))
    }

    /// While a large change is taken in, somebody sent to a new place gets a way there soon, and the change is not put off for long either.
    func testANewGoalDoesNotWaitForALargeChange() {
        func steps(_ goals: Int) -> (change: Int, waits: [Int]) {
            let y = Self.yard(4), s = Self.surface(y), f = Fields(surface: s), work = 2000
            for k in 0..<6 { f.prepare(f.goal([[2 + Float(k), 2, 0]]), .person) }
            f.refresh(y, work: .max)
            y.put(.init(low: [1, 1, 2.2], high: [Self.side - 1, Self.side - 1, 2.4])); f.refresh(y, work: work)
            let new = (0..<goals).map { f.goal([[2, 3 + Float($0), 0]]) }; for g in new { f.prepare(g, .person) }
            var waits = [Int](repeating: 0, count: goals), n = 1
            while !f.isSettled, n < 5000 { f.refresh(y, work: work); n += 1; for k in 0..<goals where waits[k] == 0 && f.isReady(new[k], .person) { waits[k] = n } }
            // Both ways of building end in the same fields.
            let anew = Fields(surface: Self.surface(y)); for k in 0..<goals { let g = anew.goal([[2, 3 + Float(k), 0]]); anew.prepare(g, .person); anew.refresh(y, work: .max)
                for p in stride(from: Float(0.5), to: Self.side, by: 0.7) { for q in stride(from: Float(0.5), to: Self.side, by: 0.7) { XCTAssertEqual(f.distance(from: [p, q, 0], goal: new[k], size: .person), anew.distance(from: [p, q, 0], goal: g, size: .person)) } } }
            return (n, waits)
        }
        let alone = steps(0), some = steps(3)
        print("PATHS a large change alone \(alone.change) steps; with three new goals \(some.change), ready after \(some.waits)")
        XCTAssertGreaterThan(alone.change, 40)
        XCTAssertLessThan(some.waits.max()!, alone.change / 2); XCTAssertGreaterThan(some.waits.min()!, 0); XCTAssertLessThan(some.change, alone.change * 2)
    }

    /// Every way is the best one by the distances the ways themselves add up to, and ways are open from both ends.
    private func fault(_ f: Fields, _ g: GoalID, _ size: SizeClass) -> String? {
        let s = f.surface, w = f.ways(g, size), c = Int(size.rawValue)
        /// Wading costs five; for people, a cell with any way shut costs three, and one shut on two opposite sides forty more.
        func toll(_ n: Int) -> Int32 { let o = s.open[n * 3], gap = (0..<4).contains { o >> UInt8($0) & 1 == 0 && o >> UInt8($0 + 4) & 1 == 0 }
            return (s.water[n] == 0 ? 0 : Way.wet) + (size == .person ? (o != 255 ? 3 : 0) + (gap ? 40 : 0) : 0) }
        func far(_ n: Int) -> Int32 { var n = n, sum: Int32 = 0
            while w(n) != Way.arrived { if w(n) == 0 || sum > 1 << 20 { return .max }
                sum += Way.cost(Int(w(n)) - 1) + toll(n); n = s.across(n, Int(w(n)) - 1, giant: c == 2) }
            return sum }
        for n in 0..<s.nodes where s.open[n * 3 + c] != 0 {
            for d in 0..<8 where s.open[n * 3 + c] >> UInt8(d) & 1 != 0 {
                let m = s.across(n, d, giant: c == 2)
                if s.open[m * 3 + c] >> UInt8(d ^ 4) & 1 == 0 || s.across(m, d ^ 4, giant: c == 2) != n { return "\(size) one-way street at \(s.column(n)) \(d)" }
                let a = far(n), b = far(m)
                if b != .max, a > b + Way.cost(d) + toll(n) { return "\(size) longer than need be at \(s.column(n)): \(a), \(b) next door" }
            }
        }
        return nil
    }

    // MARK: The city

    private static func city() -> (BoxWorld, Fields) {
        let w = BoxWorld(); return (w, Fields(surface: surface(w, low: [0, 0, -4], high: [200, 250, 40]))) }

    func testTheBridgeIsTheOnlyWayAndEditsCloseAndOpenIt() {
        let (w, f) = Self.city(), south = SIMD3<Float>(80, 60, 0), north = SIMD3<Float>(80, 200, 0)
        let goal = f.goal([north])
        XCTAssertEqual(f.surface.droppedFloors, 0)
        XCTAssertEqual(f.heading(from: south, goal: goal, size: .person), .zero, "not ready is not the same as no way")
        f.refresh(w, work: .max)
        XCTAssertNotNil(f.heading(from: south, goal: goal, size: .person)); XCTAssertTrue(f.portals.connected(south, north, .vehicle))
        // Giants need no bridge: they wade and climb out at the low bank.
        XCTAssertTrue(f.portals.connected([20, 95, 0], [20, 156, 0], .giant))
        w.place(low: [76, 120, -1], high: [84, 121, 3], material: .stone, instance: 5000)
        f.refresh(w, work: .max)
        XCTAssertNil(f.heading(from: south, goal: goal, size: .person)); XCTAssertFalse(f.portals.connected(south, north, .vehicle))
        w.apply(.box(low: [79, 119, 0], high: [81, 122, 3], char: false), to: 5000)
        f.refresh(w, work: .max)
        XCTAssertNotNil(f.heading(from: south, goal: goal, size: .person))
        w.apply(.box(low: [76, 110, -3], high: [84, 114, 3], char: false), to: BoxWorld.bridgeID)
        f.refresh(w, work: .max)
        XCTAssertNil(f.heading(from: south, goal: goal, size: .person), "a missing span")
        w.apply(.restore(fraction: 1), to: BoxWorld.bridgeID); f.refresh(w, work: .max)
        XCTAssertNotNil(f.heading(from: south, goal: goal, size: .person))
    }

    func testADoorwayIsFoundWhereverItLiesOnTheLattice() {
        var found: [(Float, Int)] = []
        for width: Float in [0.6, 0.7, 0.8, 0.9, 1, 1.1, 1.2, 1.4, 1.8] {
            var n = 0
            for k in 0..<50 { let y = Yard(), a = 6 + Float(k) * 0.0213, wall = 7.8 + Float(k % 7) * 0.09
                y.boxes = [.init(low: [-1, wall, -1], high: [a, wall + 0.4, 3]), .init(low: [a + width, wall, -1], high: [17, wall + 0.4, 3])]
                if Portals(surface: Self.surface(y)).connected([3, 3, 0], [3, 13, 0], .person) { n += 1 } }
            found.append((width, n))
            // On a lattice of half a unit a door less than twice a body's width can be missed. Never one of 1.2 or more.
            if width >= 1.2 { XCTAssertEqual(n, 50, "door \(width) wide") }
        }
        print("PATHS doorways found of 50, by width: \(found)")
    }

    /// Two streams meeting in a gap for one body lock: people take a wide opening a few steps further on, and the gap when there is no other.
    func testAGapForOneBodyIsLeftForAWideOpeningNearBy() {
        func crossing(_ wide: Bool) -> Float? {
            let y = Yard(); y.boxes = [.init(low: [-1, 7.8, -1], high: [4.85, 8.2, 3]), .init(low: [5.65, 7.8, -1], high: [wide ? 9 : 17, 8.2, 3]), .init(low: [12, 7.8, -1], high: [17, 8.2, 3])]
            let f = Fields(surface: Self.surface(y)), goal = f.goal([[5.25, 13, 0]]); f.prepare(goal, .person); f.refresh(y, work: .max)
            var p = SIMD3<Float>(5.25, 3, 0)
            for _ in 0..<2000 { if p.y > 8 { return p.x }; guard let h = f.heading(from: p, goal: goal, size: .person), h != .zero else { return nil }; p += [h.x * 0.05, h.y * 0.05, 0] }
            return nil }
        XCTAssertGreaterThan(crossing(true) ?? 0, 9); XCTAssertLessThan(crossing(false) ?? 99, 5.65)
    }

    func testAnswersDoNotDependOnWhoAsksFirst() {
        let (w, f) = Self.city(), (_, g) = Self.city()
        let spots = (0..<4000).map { SIMD3<Float>(Float($0 % 200), Float($0 * 7 % 250), 0) }, ends: [SIMD3<Float>] = [[80, 200, 0], [40, 23, 0], [158, 60, 0]]
        let a = ends.map { f.goal([$0]) }, b = ends.map { g.goal([$0]) }
        for step in 0..<20 {
            var alone = spots.indices.map { f.heading(from: spots[$0], goal: a[$0 % 3], size: $0 % 50 == 0 ? .giant : .person) }
            nonisolated(unsafe) let paths = g
            let together = [SIMD2<Float>?](unsafeUninitializedCapacity: spots.count) { out, n in
                nonisolated(unsafe) let out = out
                DispatchQueue.concurrentPerform(iterations: 8) { t in for i in stride(from: 7 - t, to: spots.count, by: 8) {
                    (out.baseAddress! + i).initialize(to: paths.heading(from: spots[i], goal: b[i % 3], size: i % 50 == 0 ? .giant : .person)) } }
                n = spots.count }
            XCTAssertEqual(alone, together, "step \(step)"); alone.removeAll()
            if step == 9 { w.place(low: [76, 120, -1], high: [84, 121, 3], material: .stone, instance: 5000) }
            f.refresh(w, work: 60_000); g.refresh(w, work: 60_000)
        }
        XCTAssertNotEqual(f.heading(from: [100, 23, 0], goal: a[1], size: .person), .zero)
    }

    func testTheUpperFloorIsReachedByTheStair() {
        let (_, f) = Self.city(), plot = BoxWorld().plots[Int(BoxWorld.twoStoreyID)]
        let up = SIMD3(plot.high.x - 6, plot.high.y - 4, BoxWorld.upperFloor), down = SIMD3(up.x, up.y, 0)
        XCTAssertTrue(f.portals.connected([80, 60, 0], up, .person)); XCTAssertFalse(f.portals.connected([80, 60, 0], up, .vehicle))
        let a = f.surface.stand(up, .person), b = f.surface.stand(down, .person)
        XCTAssertEqual(f.surface.position(of: a, size: .person).z, 1.6, accuracy: 0.02); XCTAssertEqual(f.surface.position(of: b, size: .person).z, 0, accuracy: 0.02)
    }

    func testABusyStreetIsLeftForAnEmptyOne() {
        let (w, f) = Self.city(), grid = SpatialGrid(low: [0, 0], high: [200, 250], capacity: 4000), store = Store(capacity: 4000)
        let a = SIMD3<Float>(100, 23, 0), b = SIMD3<Float>(140, 23, 0)
        let goal = f.goal([b], crowded: true, measured: true); f.prepare(goal, .person); f.refresh(w, work: .max)
        let short = f.distance(from: a, goal: goal, size: .person)!
        for i in 0..<1200 { _ = store.spawn(.civilian, at: [118 + Float(i % 40) * 0.09, 21 + Float(i / 40) * 0.13], height: 0) }
        grid.build(store.columns, rows: store.rows); f.weigh(grid); f.refresh(w, work: .max)
        let long = f.distance(from: a, goal: goal, size: .person)!
        XCTAssertGreaterThan(long, short + 5)
        var p = a, inCrowd = 0
        for _ in 0..<6000 { guard let h = f.heading(from: p, goal: goal, size: .person), h != .zero else { break }; p += [h.x * 0.05, h.y * 0.05, 0]
            // The corner at 122, 25 is on every way round, so its bin does not count.
            if p.x > 118, p.x < 121, p.y > 21, p.y < 24.9 { inCrowd += 1 } }
        XCTAssertLessThan(simd_distance(p, b), 1); XCTAssertEqual(inCrowd, 0)
    }

    // MARK: Streets

    /// A grid of two-way streets 25 apart; the outer junctions have a stub from outside and a bay stands on every lane.
    private static func streets(_ n: Int) -> StreetPlan {
        var lanes: [StreetPlan.Lane] = [], zebras: [StreetPlan.Crossing] = [], bays: [StreetPlan.Bay] = []
        func road(_ a: Int, _ b: Int, _ p: SIMD3<Float>, _ q: SIMD3<Float>, _ rank: UInt8) {
            let u = simd_normalize(q - p), side = SIMD3(-u.y, u.x, 0) * 0.9
            lanes.append(.init(from: Int32(a), to: Int32(b), start: p + u * 3 + side, end: q - u * 3 + side, rank: rank))
            lanes.append(.init(from: Int32(b), to: Int32(a), start: q - u * 3 - side, end: p + u * 3 - side, rank: rank))
        }
        for y in 0..<n { for x in 0..<n { let p = SIMD3(Float(x), Float(y), 0) * 25
            if x + 1 < n { road(y * n + x, y * n + x + 1, p, p + [25, 0, 0], y == n / 2 ? 2 : 0) }
            if y + 1 < n { road(y * n + x, y * n + n + x, p, p + [0, 25, 0], 1) }
        } }
        for l in stride(from: 0, to: lanes.count, by: 2) {
            if l % 6 == 0 { zebras.append(.init(lanes: [Int32(l), Int32(l + 1)], stations: [lanes[l].length + 0.8, -0.8])) }
            if l % 10 == 0 { zebras.append(.init(lanes: [Int32(l), Int32(l + 1)], stations: [14, lanes[l].length - 14])) }
            for k in 0..<2 { let v = lanes[l + k], d = (v.end - v.start) / v.length
                bays.append(.init(lane: Int32(l + k), station: 9, place: v.start + d * 9 + SIMD3(d.y, -d.x, 0) * 1.2, yaw: atan2(d.y, d.x), length: 3)) }
        }
        return StreetPlan(junctions: n * n, lanes: lanes, crossings: zebras, bays: bays)
    }

    func testTrafficNeverClashesAndNobodyWaitsForEver() { traffic(share: 2, steps: 40_000, trips: 1500); traffic(share: 3, steps: 25_000, trips: 1000) }
    private func traffic(share: Int, steps: Int, trips least: Int) {
        let t = Lanes(plan: Self.streets(5)), bays = t.plan.bays.count
        var dice = Dice(state: 4), rows: [Int32] = [], trips = 0, longest: Int32 = 0, onStripes = 0
        for b in 0..<bays where b % 4 < share { rows.append(t.add(length: b % 6 == 0 ? 2.6 : 2.1, width: 0.9, bay: Int32(b))!) }
        var still = Array(repeating: 0, count: rows.count), last = rows.map { t.pose($0)!.place }
        for step in 0..<steps {
            for (k, i) in rows.enumerated() {
                if t.cars[Int(i)].place == .bay, dice.below(60) == 0 { if t.park(i, in: Int32(dice.below(bays))) { trips += 1; t.setEmergency(i, dice.below(12) == 0) } }
                let c = t.cars[Int(i)], p = t.pose(i)!.place
                if simd_distance(p, last[k]) > 0.6 { return XCTFail("car \(i) jumped \(simd_distance(p, last[k])) at step \(step): \(c)") }
                still[k] = c.place != .bay && p == last[k] ? still[k] + 1 : 0; last[k] = p; longest = max(longest, Int32(still[k]))
            }
            for z in t.plan.crossings.indices { t.people(at: Int32(z), waiting: (step / 90 + z) % 3 == 0 ? 6 : 0, on: 0) }
            let before = rows.map { t.pose($0)!.place }
            t.step(1 / 30)
            // By eye, not by the traffic's own book-keeping: does a car roll over stripes people were told to use?
            for (z, zebra) in t.plan.crossings.enumerated() where t.mayWalk(Int32(z)) { for (l, s) in zip(zebra.lanes, zebra.stations) {
                let lane = t.plan.lanes[Int(l)], u = (lane.end - lane.start) / lane.length, middle = lane.start + u * s
                for (k, i) in rows.enumerated() where t.cars[Int(i)].place != .bay {
                    let (p, d) = t.pose(i)!, off = p - middle, on = abs(simd_dot(off, u)) < 0.44 + t.cars[Int(i)].length / 2
                    if p != before[k], on, simd_length(off - u * simd_dot(off, u)) < 0.6, abs(d.x * u.x + d.y * u.y) > 0.9 { onStripes += 1 } } } }
            if t.clashes > 0 { return XCTFail("clash at step \(step)") }
            // On a lane nobody overlaps.
            if step % 7 == 0 { for l in t.plan.lanes.indices { let on = t.cars.filter { $0.place == .lane && $0.lane == Int32(l) }.sorted { $0.station < $1.station }
                for (a, b) in zip(on, on.dropFirst()) where b.station - a.station < (a.length + b.length) / 2 - 0.01 { return XCTFail("overlap on lane \(l) at \(step): \(a) \(b)") } } }
        }
        print("PATHS traffic: \(rows.count) cars for \(bays) bays, \(trips) trips in \(steps) steps, longest stand \(longest) steps, \(onStripes) car steps on stripes in use")
        XCTAssertGreaterThan(trips, least); XCTAssertLessThan(longest, 1800); XCTAssertEqual(onStripes, 0)
    }

    func testAnEmergencyGoesFirstAndAShutLaneIsLeftOut() {
        // Two cars reach one crossing together, from a boulevard and a side street.
        func race(urgent: Bool) -> Int {
            let plan = StreetPlan(junctions: 5, lanes: [
                .init(from: 0, to: 4, start: [0, 0, 0], end: [20, 0, 0], rank: 2), .init(from: 1, to: 4, start: [23, -23, 0], end: [23, -3, 0]),
                .init(from: 4, to: 2, start: [26, 0, 0], end: [46, 0, 0], rank: 2), .init(from: 4, to: 3, start: [23, 3, 0], end: [23, 23, 0])])
            let t = Lanes(plan: plan), a = t.add(length: 2.1, width: 0.9, entering: 0)!, b = t.add(length: 2.1, width: 0.9, entering: 1)!
            XCTAssertTrue(t.send(a, to: 2)); XCTAssertTrue(t.send(b, to: 3)); t.setEmergency(b, urgent)
            if urgent { t.setEmergency(a, false) }
            for _ in 0..<600 { t.step(1 / 30); if t.cars[Int(a)].place == .turn { return 0 }; if t.cars[Int(b)].place == .turn { return 1 } }
            return -1
        }
        XCTAssertEqual(race(urgent: false), 0); XCTAssertEqual(race(urgent: true), 1)
        let t = Lanes(plan: Self.streets(3))
        XCTAssertTrue(t.connected(0, 10))
        for l in t.plan.lanes.indices where t.plan.lanes[l].to == t.plan.lanes[10].from { t.shut(Int32(l), true) }
        XCTAssertFalse(t.connected(0, 10))
        for l in t.plan.lanes.indices { t.shut(Int32(l), false) }
        XCTAssertTrue(t.connected(0, 10))
        // One bay, one owner.
        let a = t.add(length: 2.1, width: 0.9, bay: 0)!, b = t.add(length: 2.1, width: 0.9, bay: 3)!
        XCTAssertTrue(t.park(a, in: 6)); XCTAssertFalse(t.park(b, in: 6)); XCTAssertNil(t.add(length: 2, width: 0.9, bay: 6))
        t.remove(a); XCTAssertTrue(t.park(b, in: 6))
    }

    // MARK: Bench

    func testBench() throws {
        guard ProcessInfo.processInfo.environment["PATH_BENCH"] != nil else { throw XCTSkip("set PATH_BENCH=1") }
        func ms(_ runs: Int, _ f: () -> Void) -> String {
            var t: [Double] = []
            for _ in 0..<runs { let a = DispatchTime.now().uptimeNanoseconds; f(); t.append(Double(DispatchTime.now().uptimeNanoseconds - a) / 1e6) }
            t.sort(); return String(format: "median %.3f ms, best %.3f, worst %.3f", t[runs / 2], t[0], t[runs - 1])
        }
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        var load = [0.0, 0, 0]; getloadavg(&load, 3); print("BENCH load \(load)")
        let w = BoxWorld()
        print("BENCH city surface:", ms(5) { _ = Self.surface(w, low: [0, 0, -4], high: [200, 250, 40]) })
        let s = Self.surface(w, low: [0, 0, -4], high: [200, 250, 40])
        print("BENCH city portals:", ms(5) { _ = Portals(surface: s) })
        let f = Fields(surface: s), open = (0..<s.nodes).filter { s.floor[$0] != Surface.nothing && s.fits($0, .person) }
        let main = f.portals.island(s.stand([80, 60, 0], .person), .person), street = open.filter { f.portals.island($0, .person) == main }
        print("BENCH sheets \(s.sheets), cells for people \(open.count), joined to the streets \(street.count), surface \(s.bytes / 1024) KB, portals \(f.portals.bytes / 1024) KB")
        let far = f.goal([[80, 200, 0]]); f.prepare(far, .person); f.refresh(w, work: .max)
        print("BENCH one field, whole city:", ms(15) { f.move(far, to: [[Float.random(in: 40...160), 199, 0]]); f.refresh(w, work: .max) })
        for work in [30_000, 50_000, 80_000] {
            var steps = 0, worst: [Double] = []
            for i in 0..<9 { f.move(far, to: [[Float(60 + i), 199, 0]]); var top = 0.0
                repeat { let a = DispatchTime.now().uptimeNanoseconds; f.refresh(w, work: work); steps += 1
                    top = max(top, Double(DispatchTime.now().uptimeNanoseconds - a) / 1e6) } while !f.isSettled
                worst.append(top) }
            worst.sort(); print("BENCH work \(work): \(steps / 9) steps a field, dearest step median \(worst[4]) ms, worst \(worst[8])")
        }
        // Fifty buildings, bodies anywhere on the streets, sorted by unit bin as the store's grid hands them out.
        var dice = Dice(state: 1)
        let ends = (0..<50).map { _ in s.position(of: street[dice.below(street.count)], size: .person) }, homes = ends.map { f.goal([$0]) }
        for g in homes { f.prepare(g, .person) }; f.refresh(w, work: .max)
        print("BENCH realistic day, 50 buildings: \(f.bytes / 1024) KB in all")
        var bodies = (0..<20_000).map { _ in (s.position(of: street[dice.below(street.count)], size: .person), homes[dice.below(50)]) }
        func ask() -> SIMD2<Float> { var sum = SIMD2<Float>.zero; for (p, g) in bodies { sum += f.heading(from: p, goal: g, size: .person) ?? .zero }; return sum }
        var sink = SIMD2<Float>.zero
        let airy = bodies.filter { let n = s.own($0.0, .person); return s.open[n * 3] == 255 && s.fit[n] & 8 != 0 }.count
        print("BENCH bodies with room all round: \(airy) of 20,000")
        for i in 0..<9 { f.move(far, to: [[Float(60 + i), 199, 0]]); for _ in 0..<8 { f.refresh(w, work: 20_000) } }
        _ = Self.spots; counted = 0; hook(true)
        for i in 0..<40 { if i % 5 == 0 { f.move(far, to: Self.spots[i % 7]) }; f.refresh(w, work: 20_000); for (p, g) in bodies.prefix(2000) where f.heading(from: p, goal: g, size: .person) == nil { counted += 1000 } }
        hook(false); print("BENCH allocations in 40 warm steps with 8 goals moved: \(counted)")
        print("BENCH 20,000 lookups, any order, 50 goals:", ms(31) { sink += ask() })
        bodies.sort { (Int($0.0.y), Int($0.0.x)) < (Int($1.0.y), Int($1.0.x)) }
        print("BENCH 20,000 lookups, sorted, 50 goals:", ms(31) { sink += ask() })
        for i in bodies.indices { bodies[i].1 = homes[i % 3] }
        print("BENCH 20,000 lookups, sorted, 3 goals:", ms(31) { sink += ask() })
        // What routes over portals would cost instead: longer ways.
        var longer: [Float] = [], out: [SIMD3<Float>] = []
        for k in 0..<300 { let g = homes[k % 50], p = s.position(of: street[dice.below(street.count)], size: .person), whole = f.distance(from: p, goal: g, size: .person)!
            guard whole > 10, f.portals.route(from: p, to: ends[k % 50], size: .person, into: &out) else { continue }
            var sum: Float = 0; for (a, b) in zip(out, out.dropFirst()) { let d = abs(b - a); sum += max(d.x, d.y) + 0.4 * min(d.x, d.y) }
            longer.append(sum / whole) }
        longer.sort(); print("BENCH portal route against field, same measure: median \(longer[longer.count / 2]), worst tenth \(longer[longer.count * 9 / 10]), worst \(longer.last!)")
        print("BENCH doors for people: \(f.portals.doorCount(.person)), regions \(f.portals.regionCount(.person))")
        print("BENCH giant's route over the bay:", ms(31) { _ = f.portals.route(from: [80, 50, 0], to: [80, 200, 0], size: .giant, into: &out) }, "corners \(out.count)")
        // An outbreak on top: safety, prey, posts, bridgeheads; measured and wary of crowds. Two for giants.
        let mass = (0..<8).map { _ in f.goal([s.position(of: street[dice.below(street.count)], size: .person)], crowded: true, measured: true) }
        for g in mass { f.prepare(g, .person) }; for g in mass.prefix(2) { f.prepare(g, .giant) }; f.refresh(w, work: .max)
        print("BENCH outbreak, 50 buildings + 8 mass goals + 2 for giants: \(f.bytes / 1024) KB in all")
        let grid = SpatialGrid(low: [0, 0], high: [200, 250], capacity: 20_000), store = Store(capacity: 20_000)
        for (p, _) in bodies { _ = store.spawn(.civilian, at: [p.x, p.y], height: 0) }; grid.build(store.columns, rows: store.rows)
        print("BENCH counting the crowd into prices:", ms(9) { f.weigh(grid) }); f.refresh(w, work: .max)
        // Edits with every field live.
        var n = 0
        print("BENCH hole in a wall, 61 fields repaired:", ms(15) { let p = w.plots[(n * 7) % 40]; n += 1
            w.apply(.sphere(center: [p.low.x + 3, p.low.y, 0.5], radius: 0.8, char: false), to: InstanceID((n - 1) * 7 % 40)); f.refresh(w, work: .max) })
        print("BENCH one whole tile:", ms(15) { n += 1; w.place(low: [Float(8 * (n % 20)) + 0.6, 0.6, 5], high: [Float(8 * (n % 20)) + 7.4, 7.4, 5.1], material: .wood, instance: 9000); f.surface.update(w) })
        print("BENCH sink \(sink.x.isFinite)")
    }
}

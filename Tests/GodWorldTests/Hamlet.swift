import simd
import VoxelEngine
@testable import WorldSim
@testable import GodWorld

/// A flat pretend village for tests: bodies that go where they are sent, and nothing else. TEST DATA.
final class Hamlet: Populace {
    struct Body { var b: Being, errand: Errand? = nil, tuning = Tuning(), camp: UInt16 = 0, isThere = true, lost: UInt16 = 0 }
    var bodies: [Body] = [], wars = Set<SIMD2<UInt16>>(), water: (SIMD2<Float>) -> Bool = { _ in false }, limit = 24_000
    let low, high: SIMD2<Float>
    // One bit per row per cell. Visiting in row order preserves seeded choices and
    // lets nested visitors run without a shared scratch array.
    private let width: Int
    private var cells: [UInt64] = []
    init(side: Float = 64) { low = .zero; high = .init(repeating: side); width = max(1, Int(ceil(side / 8))) }
    private func axis(_ x: Float) -> Int { x > 0 ? Int(min(Float(width - 1), x / 8)) : 0 }
    private func cell(_ p: SIMD3<Float>) -> Int { axis(p.y) * width + axis(p.x) }
    private func move(_ row: Int, to p: SIMD3<Float>) {
        let from = cell(bodies[row].b.place), to = cell(p)
        if from != to {
            let block = row / 64 * width * width, bit = UInt64(1) << (row % 64)
            cells[block + from] &= ~bit; cells[block + to] |= bit
        }
        bodies[row].b.place = p
    }
    var rows: Int { bodies.count }
    func being(_ row: Int) -> Being? { bodies[row].isThere ? bodies[row].b : nil }
    func being(_ id: BodyID) -> Being? { let r = Int(id.index); return r < bodies.count && bodies[r].isThere && bodies[r].b.id == id ? bodies[r].b : nil }
    func near(_ p: SIMD2<Float>, _ r: Float, _ visit: (Being) -> Bool) {
        guard r >= 0 else { return }
        let x0 = axis(p.x - r), x1 = axis(p.x + r), y0 = axis(p.y - r), y1 = axis(p.y + r)
        let size = width * width
        for start in stride(from: 0, to: bodies.count, by: 64) {
            let base = start / 64 * size
            var mask: UInt64 = 0
            if (x1 - x0 + 1) * (y1 - y0 + 1) >= 64 {
                mask = .max >> max(0, start + 64 - bodies.count)
            } else {
                for y in y0...y1 { let offset = base + y * width; for x in x0...x1 { mask |= cells[offset + x] } }
            }
            while mask != 0 {
                let row = start + mask.trailingZeroBitCount; mask &= mask - 1
                let x = bodies[row]
                if x.isThere, simd_distance(SIMD2(x.b.place.x, x.b.place.y), p) <= r, !visit(x.b) { return }
            }
        }
    }
    func footing(near p: SIMD2<Float>) -> SIMD3<Float>? { all(p .>= low) && all(p .< high) && !water(p) ? SIMD3(p, 0) : nil }
    func spawn(_ kind: BodyKind, at p: SIMD3<Float>, look: UInt16) -> BodyID? { guard bodies.count < limit else { return nil }
        let row = bodies.count, id = BodyID(index: UInt32(row), generation: 1)
        if row % 64 == 0 { cells.append(contentsOf: repeatElement(0, count: width * width)) }
        let slot = row / 64 * width * width + cell(p)
        cells[slot] |= UInt64(1) << (row % 64)
        bodies.append(.init(b: Being(id: id, kind: kind, place: p, look: look))); return id }
    private func change(_ id: BodyID, _ f: (inout Body) -> Void) { if being(id) != nil { f(&bodies[Int(id.index)]) } }
    func remove(_ id: BodyID) { guard let b = being(id) else { return }; let row = Int(id.index), slot = row / 64 * width * width + cell(b.place)
        cells[slot] &= ~(UInt64(1) << (row % 64)); bodies[row].isThere = false }
    func turn(_ id: BodyID, into kind: BodyKind, look: UInt16) { change(id) { $0.b.kind = kind; $0.b.look = look } }
    func hurt(_ id: BodyID, _ amount: Float, push: SIMD3<Float>, cause: Wound) { change(id) { x in guard !x.tuning.isShielded else { return }; x.b.health = max(0, x.b.health - amount); x.b.velocity += push; if x.b.health <= 0 { x.b.posture = .dead } } }
    func heal(_ id: BodyID, _ amount: Float) { change(id) { $0.b.health = min(1, $0.b.health + amount); if $0.b.health > 0 { $0.b.posture = .standing } } }
    func launch(_ id: BodyID, _ v: SIMD3<Float>) { change(id) { $0.b.velocity = v } }
    func sever(_ id: BodyID, _ part: Part, velocity: SIMD3<Float>) { change(id) { $0.lost |= part.mark } }
    func restore(_ id: BodyID, _ part: Part) { change(id) { $0.lost &= ~part.mark } }
    func lost(_ id: BodyID) -> UInt16 { being(id) == nil ? 0 : bodies[Int(id.index)].lost }
    var shots: [(Shot, SIMD3<Float>, SIMD3<Float>)] = []
    var missiles: [PracticeShot] = []
    func shoot(_ shot: Shot, from a: SIMD3<Float>, to b: SIMD3<Float>, by id: BodyID?, harm: Float) { shots.append((shot, a, b)) }
    func hide(_ id: BodyID, _ h: Bool) { change(id) { $0.b.isIndoors = h } }
    func place(_ id: BodyID, at p: SIMD3<Float>) { if being(id) != nil { move(Int(id.index), to: p) } }
    func order(_ id: BodyID, _ e: Errand?) { change(id) { $0.errand = e } }
    func tune(_ id: BodyID, _ t: Tuning) { change(id) { $0.tuning = t } }
    func enlist(_ id: BodyID, camp: UInt16) { change(id) { $0.camp = camp } }
    func setWar(_ a: UInt16, _ b: UInt16, _ on: Bool) { let k = SIMD2(min(a, b), max(a, b)); if on { wars.insert(k) } else { wars.remove(k) } }
    func isFree(_ low: SIMD2<Float>, _ high: SIMD2<Float>) -> Bool { true }
    func advanceMissiles(_ dt: Float) {
        for i in missiles.indices.reversed() { if missiles[i].advance(dt, self) { missiles.remove(at: i) } }
    }
    /// Everybody walks where they were sent; whoever attacks hits when near.
    func walk(_ dt: Float) { let seconds = Float(Realm.seconds(Double(dt))); advanceMissiles(seconds); for i in bodies.indices where bodies[i].isThere && !bodies[i].b.isDead { var goal: SIMD3<Float>?, fast = false
        switch bodies[i].errand { case let .go(p, run)?: goal = p; fast = run; case let .follow(o)?: goal = being(o)?.place; case let .attack(o)?: goal = being(o)?.place; fast = true; if let g = goal, simd_distance(g, bodies[i].b.place) < 0.6 { hurt(o, 0.3 * seconds * bodies[i].tuning.strength, push: .zero, cause: .claw) }
            case let .steer(v)?:
                let speed = Nature.of(bodies[i].b.kind).speed(bodies[i].b.kind, bodies[i].tuning, run: true)
                let step = v * (seconds * speed / max(speed, simd_length(v), 0.001))
                let destination = bodies[i].b.place + SIMD3(step, 0)
                move(i, to: simd_clamp(destination, SIMD3(low, -9), SIMD3(high - 0.01, 9)))
            case let .strike(p)?: goal = p; case let .feed(o)?, let .drink(o)?: goal = being(o)?.place
            case let .flee(p)?: goal = bodies[i].b.place * 2 - p; fast = true; default: break }
        if let g = goal { let d = g - bodies[i].b.place, l = simd_length(d); if l > 0.05 { let k = bodies[i].b.kind
            let pace = Nature.of(k).speed(k, bodies[i].tuning, run: fast)
            let step = d / l * min(l, pace * seconds); move(i, to: simd_clamp(bodies[i].b.place + step, SIMD3(low, -9), SIMD3(high - 0.01, 9))) } } } }
}
/// A realm on a green field, stepped by hand.
final class Trial { let hamlet: Hamlet, r: Realm
    init(side: Int = 64, seed: UInt64 = 1) { hamlet = Hamlet(side: Float(side)); var plan = WorldPlan(); plan.seed = seed; plan.shape = .blank; r = Realm(land: Land(origin: .zero, width: side, depth: side), people: hamlet, plan: plan); r.begin() }
    func run(_ seconds: Double) { for _ in 0..<Int(seconds * 30) { hamlet.walk(1 / 30); r.step(1.0 / 30) } }
    @discardableResult func wield(_ p: String, _ x: Float, _ y: Float, radius: Int = 2, from: Subject? = nil, hit: Subject? = nil) -> String? { r.wield(Stroke(p, at: [x, y], brush: .init(radius: radius), from: from, hit: hit)) } }

import simd
import VoxelEngine

// What the app shows falling, burning or hovering, as the people meet it: they keep clear of it, and whom it reaches it hurts.

/// One such thing, told anew with every publication. What is no longer named is gone.
public struct Peril: Sendable, Equatable {
    /// `landed`: the picture shows it on the ground. `beam`: the light that lifts people is on. `ray`: a giant's, on a roof; it only frightens, the fires it leaves burn.
    public enum Kind: Sendable, Equatable { case meteor(landed: Bool), fire, saucer(beam: Bool), ray }
    /// The same thing keeps its number for as long as it is told of.
    public var id: UInt64, kind: Kind
    /// Where it comes down, burns, or is overhead. `reach`: how far it hurts; `clear`: how far people keep from it.
    /// `core`: within it nothing stands afterwards, such as the block a meteor razes; `reach` and the blow begin at its edge.
    public var at: SIMD3<Float>, reach: Float, clear: Float, core: Float
    public init(id: UInt64, kind: Kind, at: SIMD3<Float>, reach: Float, clear: Float, core: Float = 0) { (self.id, self.kind, self.at, self.reach, self.clear, self.core) = (id, kind, at, reach, clear, core) }

    /// How far below and above its place it matters. What comes from the sky threatens the roofs as well.
    var storeys: ClosedRange<Float> { switch kind { case .fire: -1...1.5; case .ray: -16...4; default: -2...16 } }
}

/// The perils of this moment. A meteor strikes once: when one that was seen falling is told to have landed.
final class Perils {
    static let most = 48
    /// Steps until people see what is falling on them. Not everybody gets away.
    static let notice: UInt64 = 24
    /// How long flames take for a wound, and how much each takes: some five seconds in them are the end.
    static let sear: UInt64 = 10, burn = 18
    /// How much further than it wounds a landing meteor throws people off their feet, and how hard.
    static let gust: Float = 1.8, force: Float = 4
    /// Up and outwards in the light of the saucer.
    static let lift: Float = 3, swirl: Float = 0.9
    /// A saucer that stays in one place frightens for so many steps; then the city has got used to it, and its light leaves people alone.
    static let novelty: UInt64 = 1200, still: Float = 3
    private let list: UnsafeMutablePointer<Peril>
    private(set) var count = 0
    private var hovering: (at: SIMD3<Float>, since: UInt64)?
    /// Since when each falls.
    private var seen: [UInt64: UInt64] = [:]
    private var falling: [Peril] = [], landed: [Peril] = [], low = SIMD2<Float>.zero, high = SIMD2<Float>.zero
    init() { list = .allocate(capacity: Self.most) }
    deinit { list.deallocate() }

    var view: View { View(list: list, count: count, low: low, high: high) }
    struct View: @unchecked Sendable {
        let list: UnsafePointer<Peril>, count: Int, low, high: SIMD2<Float>
        /// The one that frightens most at `p`, as far off as a horde that frightens as much, and the way from it.
        @inline(__always) func at(_ p: SIMD2<Float>, _ z: Float) -> (far: Float, away: SIMD2<Float>) {
            var best: (far: Float, away: SIMD2<Float>) = (.infinity, .zero)
            guard count > 0, all(p .> low), all(p .< high) else { return best }
            for k in 0..<count where list[k].storeys.contains(z - list[k].at.z) {
                let d = p - SIMD2(list[k].at.x, list[k].at.y), l = simd_length(d), far = l * Dread.heard / list[k].clear
                if far < best.far, far < Dread.faint { best = (far, l > 0.01 ? d / l : SIMD2(1, 0)) } }
            return best
        }
        /// The way of somebody on an errand, led round what burns or hovers in it.
        @inline(__always) func round(_ p: SIMD2<Float>, _ z: Float, _ way: SIMD2<Float>) -> SIMD2<Float> {
            let (far, away) = at(p, z); guard far < Dread.faint else { return way }
            let into = simd_dot(way, away); guard into < 0 else { return way }
            let along = way - away * into, l = simd_length(along)
            return l > 0.1 ? along / l : SIMD2(-away.y, away.x)
        }
    }

    func tell(_ told: [Peril], _ step: UInt64) {
        guard !told.isEmpty || count > 0 || !falling.isEmpty else { return }
        landed += told.filter { p in p.kind == .meteor(landed: true) && falling.contains { $0.id == p.id } }
        falling = told.filter { $0.kind == .meteor(landed: false) }; count = 0
        seen = Dictionary(falling.map { ($0.id, seen[$0.id] ?? step) }, uniquingKeysWith: { a, _ in a })
        (low, high) = (SIMD2(repeating: .infinity), SIMD2(repeating: -.infinity))
        for p in told where p.kind != .meteor(landed: true) && count < Self.most {
            if let since = seen[p.id], step &- since < Self.notice { continue }
            if case .saucer = p.kind {
                if let h = hovering, simd_distance(h.at, p.at) < Self.still { if step &- h.since > Self.novelty { continue } } else { hovering = (p.at, step) } }
            (list + count).initialize(to: p); count += 1
            let r = p.clear * Dread.faint / Dread.heard, q = SIMD2(p.at.x, p.at.y); low = simd_min(low, q - r); high = simd_max(high, q + r) }
    }
    /// Nobody looked: what was in the air then is over, and what still is will be told of again.
    func forget() { count = 0; falling = []; landed = []; seen = [:] }

    func step(_ f: Frame, _ w: CrowdWorld) {
        for p in landed { w.life.blast(w, at: p.at, radius: p.core + p.reach * Self.gust, strength: Self.force, harm: p.reach, core: p.core, above: p.storeys.upperBound); w.note(.strike(at: p.at, force: Self.force)) }
        landed.removeAll()
        guard count > 0 else { return }
        for k in 0..<count { let p = list[k], middle = SIMD2(p.at.x, p.at.y)
            switch p.kind {
            case .fire where (f.step &+ p.id) % Self.sear == 0: reached(f, p) { w.life.hurt(f, w, $0, Self.burn, push: .zero, .crush) }
            case .saucer(beam: true): reached(f, p) { i in
                guard f.c.flags[i].isDisjoint(with: [.airborne, .stray, .limp]), f.c.posture[i] != .down, f.c.posture[i] != .rising else { return }
                let d = f.c.place[i] - middle, l = simd_length(d), out = l > 0.01 ? d / l : f.apart(i, i + 1)
                w.life.letGo(f, i); f.c.velocity[i] = (out + SIMD2(-out.y, out.x)) * Self.swirl; f.c.lift[i] = Self.lift
                f.c.flags[i].insert(.airborne); f.c.flags[i].remove([.lingering, .fighting]); f.c.posture[i] = .down }
            default: break }
            // Soldiers wait for nobody's order to get out from under it.
            guard f.step % Frame.think == 0 else { continue }
            f.grid.near(middle, p.clear) { i in
                guard f.c.flags[i].contains(.alive), Life.isArmed(f.c.kind[i]), f.c.flags[i].isDisjoint(with: [.airborne, .stray, .limp]), w.life.minds[i].act == .none, f.c.posture[i] != .down, f.c.posture[i] != .rising else { return true }
                let at = f.c.place[i], z = f.c.height[i], (far, away) = view.at(at, z); guard far < Dread.heard else { return true }
                w.life.order(f, i, f.alongEdge(at, z, away) * f.traits[Int(f.c.kind[i].rawValue)].run); f.c.posture[i] = .running; return true }
        }
    }
    /// Everybody it has hold of, but for the dead and those at work indoors.
    private func reached(_ f: Frame, _ p: Peril, _ visit: (Int) -> Void) { let c = f.c, middle = SIMD2(p.at.x, p.at.y)
        f.grid.near(middle, p.reach) { i in
            if c.flags[i].contains(.alive), Life.isPerson(c.kind[i]), c.posture[i] != .dead, c.posture[i] != .working, simd_distance(c.place[i], middle) < p.reach, p.storeys.contains(c.height[i] - p.at.z) { visit(i) }
            return true } }

    /// Drivers brake for what is about to come down ahead of them.
    func halts(_ at: SIMD2<Float>, _ heading: SIMD2<Float>) -> Bool {
        falling.contains { let to = SIMD2($0.at.x, $0.at.y) - at; return simd_dot(to, heading) > 0 && simd_length_squared(to) < $0.clear * $0.clear } }

    func fold(_ hash: UInt64) -> UInt64 { var h = hash
        for p in falling + landed + (0..<count).map({ list[$0] }) { h = (h ^ p.id ^ UInt64(p.at.x.bitPattern) << 32 ^ UInt64(p.at.y.bitPattern)) &* 0x100_0000_01b3 }
        return h }
}

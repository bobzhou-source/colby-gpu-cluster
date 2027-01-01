import simd
import VoxelEngine
import WorldSim

/// Everybody of the God Box who is neither animal nor people: `BodyKind` 124 and up. Texels, 36 to a world unit, where a townsperson stands 24 tall;
/// all face +x with the feet at 0 and their left at -y. This file holds the clay they are made of; the figures follow in one list per family.
enum FiguresMonsters {
    static let models = made.models, costumes = made.costumes, steps = made.steps

    /// What a figure is doing. Every act has its own frames; several postures share one.
    enum Act: String, CaseIterable { case stand, walk, run, stalk, strike, feed, special, reel, dead
        var frames: Int { switch self { case .walk, .run: 4; case .strike: 3; case .stand, .stalk, .feed, .special: 2; case .reel, .dead: 1 } }
        /// `aiming` is for whoever creeps up on somebody, `working` for the one thing only this kind does.
        var postures: [Posture] { switch self { case .stand: [.standing, .seated]; case .walk: [.walking, .wading, .climbing]; case .run: [.running]; case .stalk: [.aiming, .crawling, .scrambling]
            case .strike: [.striking]; case .feed: [.feeding]; case .special: [.working]; case .reel: [.staggered, .grabbed]; case .dead: [.down, .rising, .pinned, .dead] } }
        /// What is shown instead by a kind that has no such pose.
        var instead: Act { switch self { case .run, .stalk: .walk; case .feed, .special: .strike; default: .stand } }
        var isStill: Bool { self == .stand || self == .reel || self == .dead } }
    enum Fall { case back, face, side, over, own }
    struct Monster: Sendable { var kind: BodyKind, cloth: [SIMD2<UInt32>] = [], builds = 1, lacks: Set<Act> = [], falls = Fall.back, blood = Burst.red.0
        /// Dark as the night it walks in: a thin light edge keeps it from being a hole in the ground.
        var edged = false
        /// Chin height, for whoever can lose the head; 255: nothing of it comes off.
        var neck: Float = 255
        var shape: @Sendable (inout Clay, Act, Int, Int) -> Void }
    static let oil: UInt32 = 0x2A2622, sap: UInt32 = 0x7FA83A, ichor: UInt32 = 0x2B1D38, wax: UInt32 = 0xF3D27A, slime: UInt32 = 0x86D44A, dust: UInt32 = 0xCBB68A, frost: UInt32 = 0xBFE9F5

    static let all: [Monster] = nightWalkers + undead + brood + gifted + spirits + diggers + cityfolk + giants + boats
    private static let made: (models: [SceneChange], costumes: [CrowdCostume], steps: [BodyKind: [SIMD2<Float>]]) = {
        var models: [SceneChange] = [], costumes: [CrowdCostume] = [], steps: [BodyKind: [SIMD2<Float>]] = [:]
        for a in all { var known: [Act: [[ModelID]]] = [:], lengths = [SIMD2<Float>](repeating: .zero, count: a.builds)
            for act in Act.allCases where !a.lacks.contains(act) { known[act] = (0..<a.builds).map { build in
                let poses = (0..<act.frames).map { figure(a, act, $0, build) }, cycle = FootCycle(poses, running: act == .run)
                if act == .walk { lengths[build].x = cycle.measured() }; if act == .run { lengths[build].y = cycle.measured() }
                let ids = (0..<cycle.count).map { frame -> ModelID in let id = "realm.monsters.\(a.kind).\(build).\(act.rawValue)\(frame)"; models.append(.define(id, cycle.pose(frame).boxes)); return id }
                // Mostly still, now and then a breath or a glance.
                return act == .stand ? [ids[0], ids[0], ids[0], ids[1], ids[0], ids[1], ids[1], ids[0]] : act == .strike ? [ids[0], ids[1], ids[2], ids[2]] : ids } }
            if a.lacks.contains(.run) { for i in lengths.indices { lengths[i].y = lengths[i].x } }
            steps[a.kind] = lengths
            if a.neck != 255, !giants.contains(where: { $0.kind == a.kind }), !boats.contains(where: { $0.kind == a.kind }) {
                let rest = (0..<a.builds).map { build -> [ModelID] in
                    let id = "realm.monsters.\(a.kind).\(build).sleep"
                    var s = Clay(); a.shape(&s, .stand, 0, build); s.lay()
                    models.append(.define(id, s.boxes)); return [id]
                }
                var c = CrowdCostume(kind: a.kind.rawValue, posture: Posture.sleeping.rawValue, frames: rest, cloth: a.cloth)
                c.ownLegs = true; c.edged = a.edged; c.blood = a.blood
                for id in rest.joined() { c.joints[id] = [0, 255, 0] }
                costumes.append(c)
            }
            for act in Act.allCases { let frames = known[act] ?? known[act.instead] ?? known[.stand]!
                for p in act.postures { var c = CrowdCostume(kind: a.kind.rawValue, posture: p.rawValue, frames: frames, cloth: a.cloth); c.fallen = p == .dead; c.edged = a.edged && act != .dead; c.blood = a.blood; c.ownLegs = true; c.shines = act != .dead
                    // Whoever can lose the head can lose the legs too; of the others, and of those lying or bent down, nothing comes off.
                    let whole = a.neck == 255 || act == .dead || act == .feed
                    for id in Set(frames.joined()) { c.joints[id] = SIMD3(whole ? 0 : (a.neck * 0.42).rounded(), whole ? 255 : a.neck, 0) }; costumes.append(c) } } }
        // Things in flight: the build is the shot, the phase turns it. No legs, no feet: the body's place is their middle.
        let flights = Shot.allCases.map { shot in (0..<(shot == .arrow || shot == .spear ? 9 : 4)).map { turn -> ModelID in let id = "realm.monsters.round.\(shot).\(turn)"; var c = Clay(); flight(&c, shot, turn); models.append(.define(id, c.boxes)); return id } }
        for p in Act.allCases.flatMap(\.postures) { var c = CrowdCostume(kind: BodyKind.round.rawValue, posture: p.rawValue, frames: flights, cloth: [[0xF7F2E4, 0xD8604A]]); c.ownLegs = true; c.shines = true; for id in Set(flights.joined()) { c.joints[id] = SIMD3(0, 255, 0) }; costumes.append(c) }
        return (models, costumes, steps) }()
    static func figure(_ a: Monster, _ act: Act, _ beat: Int, _ build: Int) -> FootPose { var c = Clay(); a.shape(&c, act, beat, build)
        if act == .dead { switch a.falls { case .back: c.lieBack(); case .face: c.lieFace(); case .side: c.lay(); case .over: c.flip(); case .own: if c.boxes.contains(where: { $0.low.z < 0 }) { c.settle() } } }
        // Claws and hems that hang lower than the ground end at it.
        else {
            if act == .walk || act == .run {
                if Figures.hops(a.kind, young: false) { Figures.leap(&c.boxes, beat) }
                if !c.legs.isEmpty, !(a.kind == .mothman && act == .run) {
                    for i in c.boxes.indices where c.boxes[i].low.z < 0 { c.boxes[i].low.z = 0; c.boxes[i].high.z = max(c.boxes[i].high.z, 1) }
                    return FootPose(boxes: c.boxes, legs: c.legs)
                }
            }
            c.boxes.removeAll { $0.high.z <= 0 }; for i in c.boxes.indices where c.boxes[i].low.z < 0 { c.boxes[i].low.z = 0 }
        }
        return FootPose(boxes: c.boxes, legs: []) }

    // MARK: Clay
    static let coat = CrowdCostume.coat, second = CrowdCostume.trousers, ink = CityCast.ink, bone: UInt32 = 0xEBDFC0, gore: UInt32 = 0xB3202A, meat: UInt32 = 0xD8545A, cream = CityCast.cream, gold = CityCast.gold, steel: UInt32 = 0xAEB8C6
    typealias P = SIMD3<Float>
    static func dim(_ c: UInt32, _ k: Float) -> UInt32 { var o: UInt32 = 0; for s: UInt32 in [0, 8, 16] { o |= UInt32(min(255, max(0, Float(c >> s & 255) * k))) << s }; return o }
    static func chance(_ a: Int, _ b: Int) -> Float { Float(Dice.hash(UInt64(bitPattern: Int64(a)), UInt64(bitPattern: Int64(b))) >> 40) / Float(1 << 24) }
    /// 1, 0, -1, 0: the swing of a leg over the four beats of a walk.
    static func wave(_ beat: Int) -> Float { [1, 0, -1, 0][beat & 3] }
    struct Clay { var legs: [Range<Int>] = []
        var boxes: [Box] = []
        mutating func put(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: VoxelEngine.Material = .matte, glow: UInt8 = 0) { let low = P(x.rounded(), y.rounded(), z.rounded()); boxes.append(Box(low: low, high: low + P(max(1, w.rounded()), max(1, d.rounded()), max(1, h.rounded())), color: c, material: m, emission: glow)) }
        /// Across the middle.
        mutating func mid(_ x: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: VoxelEngine.Material = .matte, glow: UInt8 = 0) { put(x, -(d / 2).rounded(.down), z, w, d, h, c, m, glow: glow) }
        /// Once on each side, `y` from the middle outwards.
        mutating func pair(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: VoxelEngine.Material = .matte, glow: UInt8 = 0) { let a = y.rounded(), e = max(1, d.rounded()); put(x, a, z, w, e, h, c, m, glow: glow); put(x, -a - e, z, w, e, h, c, m, glow: glow) }
        /// Limb, neck, tail or vine: blocks between two points, given by their low corners; `to`: how thick it ends.
        mutating func rope(_ a: P, _ b: P, _ s: P, _ c: UInt32, _ m: VoxelEngine.Material = .matte, to end: P? = nil, glow: UInt8 = 0) { let d = b - a, n = max(1, Int((max(abs(d.x) / s.x, abs(d.y) / s.y, abs(d.z) / s.z) * 1.3).rounded(.up)))
            for i in 0...n { let u = Float(i) / Float(n), p = a + d * u, q = end.map { s + ($0 - s) * u } ?? s; put(p.x, p.y, p.z, q.x, q.y, q.z, c, m, glow: glow) } }
        mutating func path(_ p: [P], _ s: P, _ c: UInt32, _ m: VoxelEngine.Material = .matte, to end: P? = nil, glow: UInt8 = 0) { guard p.count > 1 else { return }; let e = end ?? s, n = Float(p.count - 1); for i in 1..<p.count { rope(p[i - 1], p[i], s + (e - s) * (Float(i - 1) / n), c, m, to: s + (e - s) * (Float(i) / n), glow: glow) } }
        /// Something round, by its middle and radii: eight-sided slices.
        mutating func ball(_ o: P, _ r: P, _ c: UInt32, _ m: VoxelEngine.Material = .matte, glow: UInt8 = 0) { let n = max(1, Int((r.z * 2).rounded())), z0 = (o.z - r.z).rounded(); var k = 0
            func ring(_ k: Int) -> SIMD2<Float> { let v = (Float(k) + 0.5) / Float(n) * 2 - 1, t = max(0, 1 - v * v).squareRoot(); return SIMD2((r.x * t).rounded(), (r.y * t).rounded()) }
            while k < n { let q = ring(k); var e = k + 1; while e < n, ring(e) == q { e += 1 }; let h = Float(e - k), z = z0 + Float(k); k = e; guard q.x > 0, q.y > 0 else { continue }; let ox = o.x.rounded(), oy = o.y.rounded()
                for f in q.min() < 3 ? [SIMD2<Float>(1, 0.6), SIMD2(0.6, 1)] : [SIMD2<Float>(1, 0.45), SIMD2(0.8, 0.8), SIMD2(0.45, 1)] { let x = max(1, (q.x * f.x).rounded()), y = max(1, (q.y * f.y).rounded()); put(ox - x, oy - y, z, x * 2, y * 2, h, c, m, glow: glow) } } }
        /// A skirt, cloak or shroud from `top` down to `low`: half widths above and below, `sway` at the hem. `torn` hangs in strips.
        mutating func robe(_ x: Float, top: Float, low: Float = 0, from a: SIMD2<Float>, to b: SIMD2<Float>, _ c: UInt32, hem: UInt32? = nil, sway: SIMD2<Float> = .zero, torn: Int? = nil) { let n = max(1, Int(((top - low) / 2).rounded(.up)))
            for i in 0..<n { let z = top - 2 * Float(i + 1), u = Float(i + 1) / Float(n), h = a + (b - a) * u, o = sway * u * u, last = i == n - 1, tone = last ? hem ?? c : c
                if last, let torn { var y = -h.y; var k = torn; while y < h.y { let l = 1 + 3 * FiguresMonsters.chance(k, 7); put(x + o.x - h.x, y + o.y, z + 2 - l, 1.5 + chanceOf(k) * 2, 2, l, tone); put(x + o.x + h.x - 2, y + o.y, z + 2 - l * 0.7, 2, 2, l * 0.7, tone); y += 3; k += 1 }; continue }
                put(x + o.x - h.x, o.y - h.y + 1, max(low, z), h.x * 2, h.y * 2 - 2, 2, tone); if h.x > 1 { put(x + o.x - h.x + 1, o.y - h.y, max(low, z), h.x * 2 - 2, h.y * 2, 2, tone) } } }
        private func chanceOf(_ k: Int) -> Float { FiguresMonsters.chance(k, 3) }
        /// Fire: tongues that lean and change with the beat. Hot in the middle.
        mutating func fire(_ x: Float, _ y: Float, _ z: Float, wide r: Float, tall h: Float, _ beat: Int, _ outer: UInt32 = 0xF2622A, _ inner: UInt32 = 0xFFD25A) { let l: Float = beat & 1 == 0 ? 1 : -1
            func tongue(_ x: Float, _ y: Float, _ r: Float, _ h: Float, _ way: Float, _ c: UInt32, _ g: UInt8) { let n = max(2, min(5, Int(h / 2))); for i in 0..<n { let u = Float(i) / Float(n), w = max(0.5, r * (1.05 - u * u * 1.1)), o = way * u * r * 0.7; put(x + o - w, y - o * 0.5 - w, z + h * u, w * 2, w * 2, h / Float(n) + 0.4, c, glow: g) } }
            tongue(x, y, r, h, l, outer, 200); tongue(x - r * 0.7, y + l * r * 0.6, r * 0.6, h * 0.62, -l, outer, 200); tongue(x + r * 0.5, y - l * r * 0.8, r * 0.55, h * 0.5, l, outer, 200)
            // The hot heart shows on the sides one sees.
            let k = max(1, r * 0.45); tongue(x + r - k + 1, y, k, h * 0.42, 0, inner, 240); tongue(x, y + r - k + 1, k, h * 0.5, 0, inner, 240) }
        /// A wing on each side, leading edge first: `up` lifts the tips, negative lowers them. Spars between panels of skin.
        mutating func wings(_ x: Float, _ y: Float, _ z: Float, span: Float, chord: Float, up: Float, _ skin: UInt32, spar: UInt32, notched: Bool = true, back: Float = 0) { var i: Float = 0; while i < span { let u = i / span, lift = up * (u < 0.4 ? u * 1.5 : 0.6 + (u - 0.4) * 0.4 / 0.6) * span * 0.9
                let deep = max(2, chord * (1 - u * 0.62) + (notched && Int(i / 2) % 3 == 1 ? -2 : 0)), rear = x - deep - back * u; pair(rear, y + i, z + lift, deep, 2, 1, Int(i / 2) % 3 == 0 ? spar : skin); pair(x - 1 - back * u, y + i, z + lift, 2, 2, 2, spar); i += 2 } }
        /// Bits and pieces on the ground.
        mutating func heap(_ seed: Int, _ n: Int, wide: Float, tall: Float, _ colours: [UInt32], size: Float = 3) { for i in 0..<n { let a = Float(i) * 2.4, r = wide * (Float(i) / Float(n)).squareRoot(), s = 1 + chanceOf(seed + i) * (size - 1), t = 1 + chanceOf(seed + i + 90) * (size - 1); put(cos(a) * r - s / 2, sin(a) * r * 0.8 - t / 2, max(0, tall * (1 - r / wide) - 1), s, t, 1 + chanceOf(seed + i + 40) * 2, colours[i % colours.count]) } }
        mutating func cityEyes(_ head: P, color: UInt32 = CityCast.ink, glow: UInt8 = 0) {
            let (left, right) = CityCast.eyes(x: Int((head.x - 3).rounded()), z: Int(head.z.rounded()), color: color, glow: glow)
            boxes.append(left); boxes.append(right)
        }
        /// Two eyes on the front of a face.
        mutating func eyes(_ x: Float, _ z: Float, _ y: Float = 1, _ c: UInt32 = FiguresMonsters.ink, size: SIMD2<Float> = [1, 1], glow: UInt8 = 0) { pair(x, y, z, 1, size.x, size.y, c, glow: glow) }
        /// Rings on the water around whatever floats.
        mutating func ripples(_ from: Float, _ to: Float, _ wide: Float, _ beat: Int, _ c: UInt32 = 0xD8F4F2) { let r = Float(beat & 1); pair(from + 2, wide / 2 + r, 0, to - from - 4, 1, 1, c); put(to + r, -wide / 4, 0, 1, wide / 2, 1, c); put(from - 1 - r, -wide / 4 - r, 0, 1, wide / 2 + 2 * r, 1, c) }

        mutating func settle() { let low = boxes.map(\.low.z).min() ?? 0; for i in boxes.indices { boxes[i].low.z -= low; boxes[i].high.z -= low } }
        private mutating func remap(_ f: (P) -> P) { for i in boxes.indices { let a = f(boxes[i].low), b = f(boxes[i].high); boxes[i].low = simd_min(a, b); boxes[i].high = simd_max(a, b) }; settle() }
        private var half: Float { ((boxes.map(\.high.z).max() ?? 0) / 2).rounded() }
        /// Over on its side, legs out; on its back with the head at +x; on its face; upside down.
        mutating func lay() { let h = half; remap { [$0.x, h - $0.z, $0.y] } }
        mutating func lieBack() { let h = half; remap { [$0.z - h, -$0.y, $0.x] } }
        mutating func lieFace() { let h = half; remap { [$0.z - h, $0.y, -$0.x] } }
        mutating func flip() { remap { [$0.x, -$0.y, -$0.z] } }
        mutating func shift(_ x: Float, _ z: Float, y: Float = 0) { for i in boxes.indices { boxes[i].low += [x, y, z]; boxes[i].high += [x, y, z] } } }

    // MARK: On two legs
    /// Where the parts ended up, for whatever only one kind has. Hands: left, right, by their low corners.
    struct Joints { var hip, top, lean: Float, head: P, hands: [P], shoulders: [P]; var face: Float { head.x } }
    enum Arms { case free, ahead, staff }
    struct Biped { var leg: Float = 9, thick: Float = 2, gap: Float = 1, digi = false, toe: Float = 1, stride: Float = 3, torso: P = [4, 6, 8], hunch: Float = 0, neck: Float = 0, head: P = [5, 6, 6], arm: Float = 8, armThick: Float = 2, claw: Float = 0
        var top = coat, legs: UInt32 = second, shoe = ink, skin: UInt32 = 0xE9B98C, sleeve: UInt32? = nil, nail = bone, arms = Arms.free, hasLegs = true, hasHead = true, rise: Float = 0
        @discardableResult func draw(_ s: inout Clay, _ act: Act, _ beat: Int) -> Joints { let A = arm; var hip = leg, lean: Float = 0, swing = SIMD2<Float>.zero, lift = SIMD2<Float>.zero, nod: Float = 0
            var d: [P] = [[0, 0, -A], [0, 0, -A]] // each hand from its shoulder, y outwards
            switch act {
            case .stand: nod = beat == 1 ? -1 : 0; d = [[0, beat == 1 ? 1 : 0, -A], [1, 0, -A]]
            case .walk: let w = wave(beat); swing = [w * stride, -w * stride]; lift = beat == 1 ? [2, 0] : beat == 3 ? [0, 2] : .zero; hip += Float(beat & 1); d = [[-w * A * 0.4, 0, -A * 0.9], [w * A * 0.4, 0, -A * 0.9]]
            case .run: let w = wave(beat); swing = [w * (stride + 2), -w * (stride + 2)]; lift = beat == 1 ? [4, 0] : beat == 3 ? [0, 4] : w > 0 ? [0, 2] : [2, 0]; hip += beat & 1 == 0 ? 1 : 0; lean = 3; d = [[A * 0.8 - w * 2, 0, -A * 0.25 + w], [A * 0.8 + w * 2, 0, -A * 0.25 - w]]
            case .stalk: hip = (hip * 0.72).rounded(); lean = 3; swing = beat == 0 ? [2, -2] : [-1, 1]; d = beat == 0 ? [[A * 0.75, 1, -A * 0.45], [A * 0.45, 0, -A * 0.7]] : [[A * 0.45, 0, -A * 0.7], [A * 0.75, 1, -A * 0.45]]
            case .strike: swing = [2, -2]; switch beat { case 0: lean = -1; d = [[1, 1, A * 0.5], [-2, 1, A * 0.7]]; case 1: lean = 2; d = [[A * 0.8, 0, 1], [A * 0.8, 0, A * 0.3]]; default: lean = 3; d = [[A * 0.6, -1, -A * 0.6], [A * 0.7, -2, -A * 0.55]] }
            case .feed: hip = 3; lean = beat == 0 ? 4 : 2; nod = beat == 0 ? -2 : 0; d = beat == 0 ? [[A * 0.5, -1, -A * 0.8], [A * 0.5, -1, -A * 0.8]] : [[A * 0.6, -2, -1], [A * 0.6, -2, -1]]
            case .special: lean = -1; nod = 1; d = [[2, A * 0.45, A * 0.6 + Float(beat)], [2, A * 0.45, A * 0.6 - Float(beat)]]
            case .reel: lean = -3; nod = 1; swing = [3, -1]; d = [[A * 0.5, A * 0.4, A * 0.2], [A * 0.3, A * 0.5, -A * 0.1]]
            case .dead: swing = .zero; d = [[0, A * 0.6, -A * 0.5], [1, A * 0.3, A * 0.5]] }
            if arms == .ahead, act != .dead, act != .feed { let j = act == .walk || act == .run ? wave(beat) : Float(beat); d = [[A, -1, j], [A, -1, -j]]; if act == .strike { d = [[A, -1, [3, 0, -3][beat]], [A, -1, [3, 0, -3][beat]]] } }
            if arms == .staff, act != .strike, act != .special, act != .dead { d[1] = [1, 5, -A * 0.4] }
            if arms == .staff, act == .strike { d[1] = beat == 0 ? [0, 1, A * 0.5] : beat == 1 ? [A * 0.9, 0, 0] : [A * 0.8, 0, -A * 0.3]; d[0] = [A * 0.4, 0, -A * 0.5] }
            hip += rise
            let t = thick, hx = -(t / 2).rounded()
            if hasLegs { if act == .feed { s.pair(-4, gap, 0, 6, t, 2, legs); s.pair(-6, gap, 0, 3, t, 1, shoe); s.pair(0, gap, 1, 3, t, 3, legs)
            } else { for (i, side) in [-gap - t, gap].enumerated() { let start = s.boxes.count; defer { s.legs.append(start..<s.boxes.count) }; let f = swing[i], l = lift[i] + rise, bend = act == .stalk ? 3 : l > rise ? 2 : f > 0 ? 1 : Float(0), h = hip - rise
                if !digi, t == 2, toe == 1, leg <= 11, hip - l >= 3, rise == 0 {
                    CityCast.step(&s.boxes, y: side, waist: hip, swing: f, lift: l, pants: legs, shoe: shoe)
                    continue
                }
                if digi { s.path([[hx, side, hip - 1], [hx + 3 + f * 0.6, side, rise + h * 0.6], [hx - 2 + f, side, l + h * 0.28], [hx + f, side, l]], [t, t, 2], legs) } else { s.path([[hx, side, hip - 1], [hx + bend + f * 0.5, side, rise + h * 0.5 + (l - rise) * 0.5], [hx + f, side, l + 1]], [t, t, 2], legs) }
                s.put(hx + f, side, l, t + toe, t, leg > 11 ? 2 : 1, shoe) } } }
            // The trunk bends forward from the hips.
            let n = max(2, Int((torso.z / 3).rounded())), h = torso.z / Float(n), wide = torso.y; var x: Float = 0
            for i in 0..<n { let u = Float(i + 1) / Float(n); x = lean * u + hunch * u * u; let w = i == 0 && n > 2 && wide > 6 ? wide - 2 : wide; s.mid(x - (torso.x / 2).rounded(), hip + h * Float(i), torso.x, w, h + 1, top) }
            let up = hip + torso.z; var hands: [P] = [], shoulders: [P] = []
            if hasHead {
                if head == [5, 6, 6] { s.boxes.append(CityCast.face(x: Int(x.rounded()), z: Int((up + neck + nod).rounded()), skin: skin)) }
                else { s.mid(x - (head.x / 2).rounded() + 1, up + neck + nod, head.x, head.y, head.z, skin) }
                if neck > 0 { s.mid(x - 1, up - 1, 2, 2, neck + 2, skin) }
            }
            for (i, sign) in [Float(-1), 1].enumerated() { let y = sign < 0 ? -wide / 2 - armThick : wide / 2, S = P(x - (armThick / 2).rounded(), y, up - armThick), H = S + P(d[i].x, d[i].y * sign, d[i].z), forward = abs(d[i].x) > A * 0.4, E = (S + H) / 2 + P(forward ? -1 : 0, sign * (forward ? 0 : 1), forward ? -2 : 0), cloth = sleeve ?? top
                s.rope(S, E, [armThick, armThick, armThick], cloth); s.rope(E, H, [armThick, armThick, armThick], claw > 0 && sleeve == nil ? cloth : skin); if sleeve != nil { s.rope(E, E + (H - E) * 0.6, [armThick, armThick, armThick], cloth) }
                s.put(H.x, H.y, H.z, armThick, armThick, armThick, skin)
                if claw > 0 { let down = d[i].z < -A * 0.6; for k in 0..<Int(armThick) { if down { s.put(H.x + Float(k & 1), H.y + Float(k), H.z - claw, 1, 1, claw, nail) } else { s.put(H.x + armThick, H.y + Float(k), H.z + Float(k & 1), claw, 1, 1, nail) } } }
                hands.append(H); shoulders.append(S) }
            return Joints(hip: hip, top: up, lean: x, head: [x - (head.x / 2).rounded() + 1 + head.x, 0, up + neck + nod], hands: hands, shoulders: shoulders) } }

    // MARK: On four
    struct Quad { var leg: SIMD2<Float> = [7, 2], body: P = [14, 6, 5], neck: SIMD2<Float> = [1, 4], head: P = [5, 4, 4], snout: P = [3, 2, 2], stride: Float = 3, fur = coat, belly: UInt32? = nil, foot = ink, digi = false, throat: Float = 3, arch: Float = 0
        /// Low corner of the head, belly, back and both ends of the trunk.
        struct Anchor { var head: P, z, top, back, front: Float }
        @discardableResult func draw(_ s: inout Clay, _ act: Act, _ beat: Int) -> Anchor { let t = leg.y; var z = leg.x, swing = SIMD4<Float>.zero, lift = SIMD4<Float>.zero, nod = SIMD2<Float>.zero, lean: Float = 0; let w = wave(beat), r = stride
            switch act { case .walk: swing = [w * r, -w * r, -w * r, w * r]; lift = beat == 1 ? [2, 0, 0, 2] : beat == 3 ? [0, 2, 2, 0] : .zero; z += Float(beat & 1)
            case .run: let q = r + 2; swing = [SIMD4(-q, -q + 1, q, q - 1), SIMD4(0, 1, 1, 0), SIMD4(q + 1, q, -q, 1 - q), SIMD4(2, 3, -q, 1 - q)][beat]; z += [2, 0, 3, 1][beat]; lift = beat == 2 ? [3, 3, 2, 2] : beat == 0 ? [2, 2, 0, 0] : beat == 3 ? [0, 0, 2, 2] : .zero; nod = [[-1, 1], [0, 0], [1, -1], [1, 0]][beat]
            case .stand: nod.y = Float(-beat); case .stalk: z -= (leg.x * 0.35).rounded(); swing = beat == 0 ? [3, -1, -2, 1] : [-1, 3, 1, -2]; nod = [2, -neck.y * 0.7]
            case .strike: lean = beat == 0 ? -2 : 2; nod = beat == 0 ? [-1, 2] : beat == 1 ? [3, 0] : [3, -2]; swing = beat == 0 ? .zero : [2, 3, -3, -2]; case .feed: nod = [1, -z - neck.y - body.z * 0.5 + 2 + Float(beat)]
            case .special: lift = [5 + Float(beat), 4 - Float(beat), 0, 0]; swing = [4, 3, 0, 0]; nod = [-1, 2]; case .reel: lean = -2; nod = [-2, 2]; swing = [3, 1, 0, -1]; case .dead: swing = [2, 3, -2, 0]; nod = [1, -3] }
            let half = body.y / 2, x0 = -(body.x / 2).rounded() + lean, x1 = x0 + body.x
            for (i, a) in [(x1 - t - 1, -half), (x1 - t - 1, half - t), (x0 + 1, -half), (x0 + 1, half - t)].enumerated() { let start = s.boxes.count; defer { s.legs.append(start..<s.boxes.count) }; let f = swing[i], l = lift[i], rear = i > 1, k = z * 0.5 + l * 0.5
                if digi && rear { s.path([[a.0, a.1, z], [a.0 + 2 + f * 0.5, a.1, z * 0.62 + l * 0.4], [a.0 - 2 + f, a.1, z * 0.32 + l], [a.0 + f, a.1, l]], [t, t, 2], fur) } else { s.path([[a.0, a.1, z], [a.0 + f * 0.5 + (l > 0 ? 2 : 0), a.1, k], [a.0 + f, a.1, l]], [t, t, 2], fur) }; s.put(a.0 + f, a.1, l, t + (digi ? 1 : 0), t, leg.x > 8 ? 2 : 1, foot) }
            s.mid(x0, z + arch, body.x * 0.45, body.y, body.z, fur); s.mid(x0 + body.x * 0.4, z + arch * 1.5, body.x * 0.3, body.y, body.z, fur); s.mid(x1 - body.x * 0.45, z, body.x * 0.45, body.y, body.z + (arch > 0 ? 0 : 1), fur); s.mid(x0 + 1, z + body.z + arch, body.x - 4, body.y - 2, 1, fur); if let belly { s.mid(x0 + 2, z, body.x - 4, body.y, 1, belly) }
            let H = P(x1 + neck.x + nod.x, 0, max(0, z + body.z - 2 + neck.y + nod.y)), nw = max(2, min(head.y, body.y) - 1); s.rope([x1 - throat - 1, -(nw / 2).rounded(.down), z + body.z - 3], [H.x, -(nw / 2).rounded(.down), H.z], [throat, nw, 3], fur)
            s.mid(H.x, H.z, head.x, head.y, head.z, fur); if snout.x > 0 { s.mid(H.x + head.x, H.z + (act == .strike && beat == 1 ? 1 : 0), snout.x, snout.y, snout.z, fur) }
            return Anchor(head: H, z: z, top: z + body.z, back: x0, front: x1) } }
}

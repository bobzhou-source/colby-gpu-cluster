import simd
import VoxelEngine
import WorldSim

/// The animals of the God Box, `BodyKind` 32 to 69. Texels, 36 to a world unit, where a townsperson stands 24 tall; all face +x with the feet at 0.
/// Coats are dyes on the two key colours, so a herd costs no more models than one animal.
enum FiguresAnimals {
    static let models = made.models, costumes = made.costumes, steps = made.steps, all = beasts + smallfolk + birds + shelled + winged + swimmers
    static let stages = Dictionary(uniqueKeysWithValues: all.map { ($0.kind, $0.builds) })
    /// Who has a way of sitting; the others rest on their feet.
    private static let sitters = Set(beasts.map(\.kind) + [.rat, .monkey])

    /// What a figure is doing. Every act has its own frames; several postures share one.
    enum Act: String, CaseIterable { case stand, walk, run, strike, eat, swim, sit, rest, dead
        var frames: Int { switch self { case .walk, .run, .swim: 4; case .stand, .strike, .eat, .rest: 2; case .sit, .dead: 1 } }
        /// Postures not named here borrow `standing`.
        var postures: [Posture] { switch self { case .stand: [.standing]; case .walk: [.walking, .carrying, .climbing, .crawling, .scrambling, .wading]; case .run: [.running, .grabbed]; case .strike: [.striking]
            case .eat: [.working, .feeding]; case .swim: [.wading]; case .sit: [.seated]; case .rest: [.sleeping]; case .dead: [.down, .pinned, .dead] } } }
    enum Fall { case side, back }
    /// `baby`: how much of its size a young one has, and how much of its head. `small`: a young one that is another thing altogether.
    struct Animal: Sendable { var kind: BodyKind, cloth: [SIMD2<UInt32>], builds = 1, lacks: Set<Act> = [.swim], falls = Fall.side, blood: UInt32? = nil, baby: SIMD2<Float> = [0.6, 0.85], small: (@Sendable (inout Clay, Act, Int) -> Void)? = nil, shape: @Sendable (inout Clay, Act, Int, Int) -> Void }

    static func cycle(_ a: Animal, _ act: Act, _ n: Int) -> FootCycle {
        let young = n >= a.builds, build = n % a.builds
        let poses = (0..<act.frames).map { beat -> FootPose in
            var c = Clay(); c.young = young
            if young, let small = a.small { small(&c, act, beat) }
            else { a.shape(&c, act, beat, build); if young { c.shrink(a.baby) } }
            if act == .rest, beat == 1 { c.breathe() }; if c.sunk { c.ripple(beat) }; if act != .dead { c.ground() }
            if act == .dead { a.falls == .side ? c.lay() : c.flip() }
            let moves = act == .walk || act == .run
            if moves && Figures.hops(a.kind, young: young) { Figures.leap(&c.boxes, beat) }
            return FootPose(boxes: c.boxes, legs: moves && a.kind != .rabbit ? c.legs : [])
        }
        return FootCycle(poses, running: act == .run)
    }
    private static let made: (models: [SceneChange], costumes: [CrowdCostume], steps: [BodyKind: [SIMD2<Float>]]) = {
        var models: [SceneChange] = [], costumes: [CrowdCostume] = [], steps: [BodyKind: [SIMD2<Float>]] = [:]
        let eggs = (0..<4).map { n -> ModelID in var c = Clay(); egg(&c, n); models.append(.define("realm.animals.egg\(n)", c.boxes)); return "realm.animals.egg\(n)" }
        for a in all {
            var lengths = [SIMD2<Float>](repeating: .zero, count: 3 * a.builds)
            // Grown, then young, then in the egg: see `Figures.look`.
            func frames(_ act: Act) -> [[ModelID]] { (0..<a.builds * 2).map { n in let build = n % a.builds, young = n >= a.builds
                let cycle = cycle(a, act, n)
                if act == .walk { lengths[n].x = cycle.measured() }; if act == .run { lengths[n].y = cycle.measured() }
                let ids = (0..<cycle.count).map { frame -> ModelID in
                    let id = "realm.animals.\(a.kind).\(build)\(young ? "y" : "").\(act.rawValue)\(frame)"
                    models.append(.define(id, cycle.pose(frame).boxes)); return id }
                // Mostly still, now and then a glance or a twitch.
                return act == .stand ? [ids[0], ids[0], ids[0], ids[1], ids[0], ids[1], ids[0], ids[0]] : ids }
                + .init(repeating: act == .dead ? [eggs[3]] : [eggs[0], eggs[0], eggs[1], eggs[0], eggs[2], eggs[0]], count: a.builds) }
            for act in Act.allCases where !a.lacks.contains(act) && (act != .sit || sitters.contains(a.kind)) { let f = frames(act)
                for p in act.postures where p != .wading || act == .swim || a.lacks.contains(.swim) { var c = CrowdCostume(kind: a.kind.rawValue, posture: p.rawValue, frames: f, cloth: a.cloth); c.fallen = p == .dead; c.shines = true; c.ownLegs = true; if let b = a.blood { c.blood = b }
                    // A belt at 0 keeps the engine from giving it a person's two legs.
                    for id in Set(f.joined()) { c.joints[id] = SIMD3(0, 255, 0) }; costumes.append(c) } }
            if a.lacks.contains(.run) { let walk = costumes.last { $0.kind == a.kind.rawValue && $0.posture == Posture.walking.rawValue }!; for p in Act.run.postures { var c = walk; c.posture = p.rawValue; costumes.append(c) }
                for i in lengths.indices { lengths[i].y = lengths[i].x } }
            steps[a.kind] = lengths }
        return (models, costumes, steps) }()

    // MARK: Modelling
    static let coat = CrowdCostume.coat, second = CrowdCostume.trousers, ink: UInt32 = 0x231F2B, cream: UInt32 = 0xF7ECD2, pink: UInt32 = 0xEC9A94, bone: UInt32 = 0xEBDFC0, foam: UInt32 = 0xD8F4F2
    struct Clay { var legs: [Range<Int>] = []
        var boxes: [Box] = [], young = false, sunk = false
        /// Where the head begins, at the back and below: what lies beyond belongs to it.
        var skull: SIMD2<Float>?
        /// A small body under a large head.
        mutating func shrink(_ k: SIMD2<Float>) { let at = skull ?? [1000, 1000]
            for i in boxes.indices { let b = boxes[i], isHead = b.low.x >= at.x - 2 && b.high.z > at.y - 0.5 && (b.low.x + b.high.x) / 2 >= at.x, q = isHead ? k.y : k.x, off = isHead ? SIMD3(at.x, 0, at.y) * (k.x - k.y) : .zero
                var low = (b.low * q + off).rounded(.toNearestOrAwayFromZero), high = (b.high * q + off).rounded(.toNearestOrAwayFromZero)
                for n in 0..<3 where high[n] <= low[n] { if n == 1, b.low.y + b.high.y < 0 { low.y = high.y - 1 } else { high[n] = low[n] + 1 } }; if b.low.z >= 0 { let d = max(0, -low.z); low.z += d; high.z += d }; boxes[i].low = low; boxes[i].high = high } }
        mutating func put(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: VoxelEngine.Material = .matte, glow: UInt8 = 0) { let low = SIMD3(x, y, z).rounded(.toNearestOrAwayFromZero), size = SIMD3(w, d, h).rounded(.down)
            boxes.append(Box(low: low, high: low + simd_max(size, .one), color: c, material: m, emission: glow)) }
        /// Across the middle.
        mutating func mid(_ x: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: VoxelEngine.Material = .matte, glow: UInt8 = 0) { put(x, -(d / 2).rounded(.down), z, w, d, h, c, m, glow: glow) }
        /// Once on each side, `y` from the middle outwards.
        mutating func pair(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: VoxelEngine.Material = .matte, glow: UInt8 = 0) { put(x, y, z, w, d, h, c, m, glow: glow); put(x, -y - d, z, w, d, h, c, m, glow: glow) }
        /// Neck, tail or trunk: a chain of blocks between two points, given by their low corners.
        mutating func rope(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ s: SIMD3<Float>, _ c: UInt32) { let d = b - a, n = max(1, (max(abs(d.x) / s.x, abs(d.z) / s.z, abs(d.y) / s.y) * 1.3).rounded(.up))
            for i in 0...Int(n) { let p = (a + d * (Float(i) / n)).rounded(.toNearestOrAwayFromZero); put(p.x, p.y, p.z, s.x, s.y, s.z, c) } }
        private mutating func settle() { let low = boxes.map(\.low.z).min() ?? 0; for i in boxes.indices { boxes[i].low.z -= low; boxes[i].high.z -= low } }
        /// Over on its side, legs out.
        mutating func lay() { let h = ((boxes.map(\.high.z).max() ?? 0) / 2).rounded(); for i in boxes.indices { let b = boxes[i]; boxes[i].low = [b.low.x, h - b.high.z, b.low.y]; boxes[i].high = [b.high.x, h - b.low.z, b.high.y] }; settle() }
        /// On its back, legs up.
        mutating func flip() { for i in boxes.indices { let b = boxes[i]; boxes[i].low = [b.low.x, -b.high.y, -b.high.z]; boxes[i].high = [b.high.x, -b.low.y, -b.low.z] }; settle() }
        mutating func shift(_ x: Float, _ z: Float) { for i in boxes.indices { boxes[i].low += [x, 0, z]; boxes[i].high += [x, 0, z] } }
        /// In: a sleeper's back rises by a texel.
        mutating func breathe() { let half = (boxes.map(\.high.z).max() ?? 0) * 0.6; for i in boxes.indices { if boxes[i].low.z >= half { boxes[i].low.z += 1 }; if boxes[i].high.z > half { boxes[i].high.z += 1 } } }
        mutating func ground() { boxes = boxes.compactMap { var b = $0; b.low.z = max(0, b.low.z); return b.high.z > b.low.z ? b : nil } }
        /// What is under water is not drawn; rings run off around what is left.
        mutating func float(_ depth: Float) { sunk = true; shift(0, -depth); skull?.y -= depth; ground() }
        mutating func ripple(_ beat: Int) { let from = boxes.map(\.low.x).min() ?? 0, to = boxes.map(\.high.x).max() ?? 0, wide = boxes.filter { $0.low.z < 2 }.map(\.high.y).max() ?? 2, r = Float(beat % 2)
            pair(from + 1 - r, wide + r, 0, ((to - from) * 0.3).rounded(), 1, 1, Self.wave); put(from - 2 - r, -1 - r, 0, 1, 2 + 2 * r, 1, Self.wave) }
        static let wave = FiguresAnimals.foam }
    private static func wave(_ beat: Int) -> Float { [1, 0, -1, 0][beat & 3] }

    /// Everybody's first coat. It rocks now and then, and in the end a crack runs across.
    private static func egg(_ s: inout Clay, _ n: Int) { let t: Float = n == 1 ? 1 : n == 2 ? -1 : 0
        s.mid(-2, 0, 4, 4, 1, coat); s.mid(-3, 1, 6, 6, 3, coat); s.put(-2, -3 + t, 4, 5, 6, 2, coat); s.put(-2, -2 + t, 6, 4, 4, 1, coat); s.put(-1, -1 + t, 7, 2, 2, 1, coat)
        for (x, y, z) in [(2, -2, 2), (2, 1, 4), (-1, -3, 4), (1, 2, 1), (-3, 0, 3), (0, 2, 5)] as [(Float, Float, Float)] { s.put(x, y + (z > 3 ? t : 0), z, 1, 1, z == 4 ? 2 : 1, second) }
        if n == 3 { for i in 0..<6 { s.mid(-3 + Float(i), Float(i % 2) + 3, 1, 6, 1, ink) }; s.put(1, 3, 0, 3, 2, 1, coat) } }

    /// The young of many that fly later: a row of soft rings on stubby feet, humping along.
    private static func grub(_ s: inout Clay, _ act: Act, _ beat: Int, _ a: UInt32, _ b: UInt32, feet: UInt32? = nil, horn: UInt32? = nil) { let moves = act == .walk || act == .run, curled = act == .rest
        let humps: [Float] = moves ? [[0, 0, 0, 0, 0], [0, 1, 2, 1, 0], [0, 2, 3, 2, 0], [0, 1, 2, 1, 0]][beat] : act == .strike && beat == 0 || act == .stand && beat == 1 ? [0, 0, 0, 1, 2] : [0, 0, 0, 0, 0], step: Float = moves ? [2, 2, 1, 2][beat] : 2
        for i in 0..<5 { let k = Float(i), x = curled ? [-3, -4, -2, 1, 2][i] : (k - 2) * step - 1, y: Float = curled ? [2, -1, -4, -4, -1][i] : -1, z = humps[i] + (feet == nil || curled ? 0 : 1)
            s.put(x, y - (i == 0 ? 0 : 1), z, 3, i == 0 ? 2 : 4, i == 0 ? 2 : 3, i & 1 == 0 ? a : b); if let feet, !curled { s.pair(x + 1, 1, humps[i], 1, 1, 1, feet) }
            if i == 4 { let e = act == .eat ? Float(beat) : 0; s.put(x + 2, y - 1, z + e, 2, 4, 3, a); if act != .rest { s.put(x + 3, y - 1, z + 1 + e, 1, 1, 1, ink); s.put(x + 3, y + 2, z + 1 + e, 1, 1, 1, ink) }; if let horn { s.put(x + 2, y - 1, z + 3 + e, 1, 1, 2, horn); s.put(x + 2, y + 2, z + 3 + e, 1, 1, 2, horn) } } } }

    /// A ball of down on two sticks.
    private static func chick(_ s: inout Clay, _ act: Act, _ beat: Int, down: UInt32, cap: UInt32, beak: UInt32) { let moves = act == .walk || act == .run, floats = act == .swim, sits = act == .rest || floats, z: Float = sits ? 0 : 2 + (moves ? Float(beat & 1) : 0), w = moves ? wave(beat) : 0
        if !sits { for side: Float in [-1, 1] { let start = s.boxes.count
            s.put(-1 - side * w, side < 0 ? -2 : 1, moves && beat == (side < 0 ? 3 : 1) ? 1 : 0, 2, 1, 2, beak)
            s.legs.append(start..<s.boxes.count) } }
        s.mid(-3, z, 6, 4, 4, down); s.mid(-2, z, 4, 6, 3, down); s.mid(-4, z + 2, 1, 2, 1, down); let flap = act == .run || act == .strike || act == .stand && beat == 1; s.pair(-2, 3, z + (flap ? 2 : 1), 3, flap ? 2 : 1, flap ? 1 : 2, cap)
        let h: SIMD2<Float> = act == .eat ? [2, Float(beat)] : act == .strike && beat == 1 ? [3, z + 2] : act == .rest ? [0, 2] : [0, z + 4]
        s.mid(h.x, h.y, 4, 4, 4, down); s.mid(h.x, h.y + 3, 3, 4, 1, cap); s.mid(h.x + 4, h.y + 1, 1, 2, 1, beak); if act != .rest { s.pair(h.x + 3, 1, h.y + 2, 1, 1, 1, ink) }; if floats { s.float(1) } }
    /// Mostly head, and the legs have only just come.
    private static func tadpole(_ s: inout Clay, _ act: Act, _ beat: Int) { let moves = act == .walk || act == .run || act == .swim, w = moves ? wave(beat) : act == .stand ? Float(beat) : 0, up: Float = act == .run ? [0, 2, 3, 1][beat] : 0
        s.mid(-2, up, 6, 6, 4, coat); s.mid(-3, up, 8, 4, 3, coat); s.mid(1, up, 4, 4, 1, second); s.put(-6, -1 + w, up, 3, 2, 2, coat); s.put(-9, -1 - w, up, 3, 2, 1, coat); s.pair(-3, 3, up, 2, 1, 1, second)
        s.pair(2, 1, up + 4, 2, 1, 1, coat); if act != .rest { s.pair(3, 2, up + 3, 1, 1, 1, ink) }; if act == .eat || act == .strike { s.mid(5, up + 1, 1 + 2 * Float(beat), 2, 1, 0xE36F7A) }; if act == .swim { s.float(1) } }
    /// White all over, and two eyes nobody says no to.
    private static func pup(_ s: inout Clay, _ act: Act, _ beat: Int) { let fur: UInt32 = 0xF7F4EC, shade: UInt32 = 0xDAD9DC, b: Float = act == .walk ? [0, 1, 2, 1][beat] : 0, up: Float = act == .rest || act == .eat ? 0 : act == .strike && beat == 1 ? 1 : 2, x: Float = act == .strike ? 1 + 2 * Float(beat) : 1
        s.mid(-6, 0, 8, 6, 4, fur); s.mid(-5, 4, 6, 4, 1, fur); s.pair(-9 + b, 0, act == .stand && beat == 1 ? 1 : 0, 3, 2, 1, shade); s.pair(-1 + b, 3, 0, 3, 2, 1, shade); s.mid(0, 0, 4, 6, 2 + up, fur)
        s.mid(x, up, 6, 6, 5, fur); s.mid(x + 6, up + 1, 1, 4, 2, 0xE9E4DC); s.mid(x + 6, up + 2, 1, 2, 1, ink); if act != .rest { s.pair(x + 5, 1, up + 3, 1, 2, 1, ink) }; if act == .swim { s.float(1) } }

    // MARK: Four legs
    enum Ears { case none, point, tall, round, long, flop, side }
    enum Tail { case none, stub, thin(Float), up(Float), bushy(Float, UInt32), ringed(Float, UInt32), tuft(Float) }
    /// Where the parts ended up, for whatever only one kind has.
    struct Anchor { var z, front, back, top: Float, head: SIMD2<Float>, sway: Float }
    struct Beast { var leg: SIMD2<Float>, body: SIMD3<Float>
        /// The head's low corner: ahead of the chest, above the belly.
        var neck: SIMD2<Float>, head: SIMD3<Float>, snout = SIMD3<Float>.zero, throat: Float = 2, reach: Float = 2
        /// `face`: the colour of the head, if not the coat's.
        var fur = coat, belly: UInt32? = nil, foot: UInt32 = second, face: UInt32? = nil, muzzle: UInt32 = second, ear: UInt32 = second, nose = ink, ears = Ears.point, tail = Tail.none, rams = false, hops = false, sits = false
        @discardableResult func draw(_ s: inout Clay, _ act: Act, _ beat: Int) -> Anchor { let upright = act == .sit && sits, still = act == .rest || act == .sit && !sits, high = still ? 0 : leg.x + (upright ? 1 : 0), front = body.x - (body.x / 2).rounded(), back = front - (upright ? (body.x * 0.7).rounded() : body.x), half = body.y / 2
            var bob: Float = 0, nod = SIMD2<Float>.zero, swing = SIMD4<Float>.zero, lift = SIMD4<Float>.zero, lean: Float = 0
            switch act {
            case .walk, .swim: let w = wave(beat) * reach; swing = [w, -w, -w, w]; lift = beat == 3 ? [1, 0, 0, 1] : beat == 1 ? [0, 1, 1, 0] : .zero; bob = Float(beat & 1); nod.x = Float(beat & 1)
                if hops { swing = beat == 0 ? .zero : beat == 1 ? [1, 1, -2, -2] : beat == 2 ? [2, 2, -1, -1] : [0, 0, 1, 1]; bob = [0, 2, 2, 0][beat]; lift = SIMD4(repeating: bob) }
            case .run: let r = reach + 1; swing = [SIMD4(-r, -r + 1, r, r - 1), SIMD4(1, 0, 1, 0), SIMD4(r + 1, r, -r - 1, -r), SIMD4(1, 2, -r, 1 - r)][beat]; bob = [1, 0, hops ? 4 : 2, 1][beat]; lift = beat == 2 ? SIMD4(repeating: bob) : beat == 0 ? [1, 1, 0, 0] : beat == 3 ? [0, 0, 1, 1] : .zero; nod = [[-1, 0], [0, 0], [1, -1], [1, 0]][beat]
            case .stand: nod.y = beat == 1 ? 1 : 0
            case .strike: lean = beat == 0 ? -1 : 2; nod = rams ? (beat == 0 ? [-1, 0] : [1, -3]) : beat == 0 ? [-1, 1] : [2, -1]; swing = beat == 0 ? .zero : [1, 2, -2, -1]
            case .eat: nod = [1, 0]
            case .rest, .sit: break
            case .dead: swing = [1, 2, -1, 0] }
            let z = high + bob, x0 = back + lean, x1 = front + lean, t = leg.y
            if still { s.pair(x1 - 2, half - t, 0, 4, t, 1, foot); s.pair(x0 + 1, half - t + 1, 0, 4, t, 2, fur)
            } else if upright { s.pair(x1 - t - 1, half - t, 0, t, t, z + 1, fur); s.pair(x1 - t - 1, half - t, 0, t + 1, t, 1, foot); s.pair(x0 + 1, half - max(1, t - 1), 0, 5, t, 2, fur); s.pair(x0 + 5, half - max(1, t - 1), 0, 2, t, 1, foot)
            } else { for (i, at) in [(x1 - t - 1, -half), (x1 - t - 1, half - t), (x0 + 1, -half), (x0 + 1, half - t)].enumerated() { let start = s.boxes.count; defer { s.legs.append(start..<s.boxes.count) }; let low = lift[i], dx = swing[i]
                if leg.x >= 4 { let n = leg.x >= 6 ? 4 : 2, high = z + 2 - low; for k in 0..<n { let a = low + (high * Float(k) / Float(n)).rounded(), b = low + (high * Float(k + 1) / Float(n)).rounded(); s.put(at.0 + (dx * (1 - Float(k) / Float(n))).rounded(), at.1, a, t, t, b - a, fur) } } else { s.put(at.0 + dx, at.1, low, t, t, z - low + 1, fur) }
                s.put(at.0 + dx, at.1, low, t, t, leg.x >= 6 ? 2 : 1, foot) } }
            // On its haunches the back climbs from the ground to the shoulders.
            if upright { let n = Int(x1 - x0); for i in 0..<n { let up = (z * min(1, Float(i) * 1.5 / Float(n))).rounded(); s.mid(x0 + Float(i), up, 1, body.y, body.z + (i > n * 2 / 3 ? 1 : 0), fur) }; if let belly { s.mid(x1 - 1, z, 1, body.y - 2, body.z - 1, belly) } }
            else { s.mid(x0, z, body.x, body.y, body.z, fur); s.mid(x0 + 1, z + body.z, body.x - 2, body.y - 2, 1, fur); if let belly { s.mid(x0 + 1, z, body.x - 2, body.y, 1, belly) } }
            var h = SIMD2(x1 + neck.x, z + neck.y) + nod; if act == .eat { h.y = Float(beat); h.x += min(4, neck.y / 3).rounded() }; if act == .rest { h.y = 0 }; h.y = max(0, h.y)
            let sway: Float = act == .stand ? Float(beat) : act == .dead || still ? 0 : wave(beat + 1), top = z + body.z, lies = upright || still, rear = lies ? body.z : top
            s.skull = h
            // Behind the head, so that it stays the last thing drawn.
            switch tail { case .none: break
            case .stub: s.mid(x0 - 1, rear - 2, 1, 2, 2, ear)
            case let .thin(n): s.rope([x0 - 1, -1, rear - 2], [x0 - n, -1 + sway, max(0, rear - 1 - n)], [1, 1, 1], fur)
            // Asleep, a good tail is a blanket.
            case let .up(n): if lies { s.put(x0 - 1, half - 1, 0, 7, 2, 1, fur); s.put(x0 + 6, half - 1, 0, 2, 2, 1, second) } else { s.rope([x0 - 1, -1, top - 2], [x0 - 2, -1, top + n - 3], [1, 2, 2], fur); s.put(x0 - 1 + abs(sway), -1, top + n - 2, 2, 2, 2, second) }
            case let .bushy(n, tip): if act == .rest { s.put(x0 - 1, half - 1, 0, n - 1, 3, 3, fur); s.put(x0 + n - 2, half - 1, 0, 3, 3, 2, tip); break }; let low = lies ? 0 : max(0, top - 3 - (act == .run ? 0 : n / 3).rounded()); s.put(x0 - 2, -1, max(0, rear - 3), 3, 2, 2, fur); s.put(x0 - n + 1, -2 + sway, low, n - 2, 4, 3, fur); s.put(x0 - n - 1, -1 + sway, low, 2, 2, 2, tip)
            case let .ringed(n, ring): if act == .rest { for i in 0..<Int(n / 2) { s.put(x0 + 2 * Float(i) - 1, half - 1, 0, 2, 3, 2, i & 1 == 0 ? fur : ring) }; break }; let low = lies ? 0 : max(0, top - 3); for i in 0..<Int(n / 2) { s.put(x0 - 2 * Float(i + 1), (i > 1 ? sway : 0) - 1, low, 2, 2, 2 + (i > 0 ? 1 : 0), i & 1 == 0 ? fur : ring) }
            case let .tuft(n): s.rope([x0 - 1, -1, rear - 2], [x0 - 2, -1 + sway, max(1, rear - n)], [1, 1, 2], fur); s.put(x0 - 3, -1 + sway, max(0, rear - n - 1), 2, 2, 2, ear) }
            let w = min(head.y, body.y) - (head.y > 4 ? 2 : 0), root = SIMD3(x1 - throat - 1, -w / 2, top - 3); if h.y > top - 2 || h.x > x1 - 1 || act == .eat { s.rope(root, [h.x, -w / 2, h.y], [throat, w, 3], fur) }
            let skin = face ?? fur; s.mid(h.x, h.y, head.x, head.y, head.z, skin); let f = h.x + head.x, bites = act == .strike && beat == 1 && !rams
            if snout.x > 0 { s.mid(f, h.y + (bites ? 1 : 0), snout.x, snout.y, snout.z, muzzle); s.mid(f + snout.x - 1, h.y + snout.z - 1 + (bites ? 1 : 0), 1, 2, 1, nose); if bites { s.mid(f - 1, h.y - 1, snout.x, 2, 1, muzzle); s.mid(f, h.y, snout.x - 1, 2, 1, 0xB23A3E) } }
            if act == .dead { s.pair(f - 2, head.y / 2 - 1, h.y + head.z - 2, 2, 1, 1, ink) } else if act != .rest { s.pair(f - 1, head.y / 2 - 1, h.y + head.z - 2, 1, 1, 1, ink) }
            let e = h.y + head.z, w2 = head.y / 2
            switch ears { case .none: break
            case .point: s.pair(h.x + 1, w2 - 2, e, 2, 2, 1, fur); s.pair(h.x + 1, w2 - 1, e + 1, 1, 1, 1, fur); s.pair(h.x + 2, w2 - 1, e, 1, 1, 1, ear)
            case .tall: s.pair(h.x, w2 - 2, e, 2, 2, 2, fur); s.pair(h.x, w2 - 1, e + 2, 1, 1, 1, ear)
            case .round: s.pair(h.x, w2 - 1, e - 1, 2, 2, 2, fur); s.pair(h.x + 1, w2, e - 1, 1, 1, 1, ear)
            case .long: let back: Float = act == .run ? 2 : 0; s.pair(h.x - back, w2 - 1, e, act == .run ? 3 : 2, 1, act == .run ? 2 : 5, fur); s.pair(h.x + 1 - back, w2 - 1, e + 1, 1, 1, act == .run ? 1 : 3, pink)
            case .flop: s.pair(h.x, w2, e - 3, 2, 1, 3, ear)
            case .side: s.pair(h.x, w2, e - 2, 2, 2, 1, ear) }
            return Anchor(z: z, front: x1, back: x0, top: top, head: h, sway: sway) } }

    private static let beasts: [Animal] = [
        // Wears a collar with a bell: somebody's, though it would never say whose.
        .init(kind: .cat, cloth: [[0xE89A45, 0xFBE9C8], [0x3A3844, 0xF2EDE4], [0x9BA3AE, 0xE9EDF0], [0xF2E6D2, 0x8A5A3C], [0x6E5846, 0xD9B98C]]) { s, act, beat, _ in
            let a = Beast(leg: [3, 1], body: [9, 4, 4], neck: [-1, 3], head: [5, 6, 5], snout: [1, 2, 2], ear: pink, nose: 0xD9736F, tail: .up(6), sits: true).draw(&s, act, beat)
            s.mid(a.front - 1, a.top - 1, 1, 4, 1, 0xC9343F); if act != .sit { for i in 0..<3 { s.mid(a.back + 1 + 2 * Float(i), a.top - 1, 1, 4, 1, second); s.mid(a.back + 1 + 2 * Float(i), a.top, 1, 2, 1, second) } }; s.mid(a.head.x + 1, a.head.y + 4, 1, 4, 1, second); s.mid(a.head.x + 3, a.head.y + 4, 1, 2, 1, second) },
        .init(kind: .rabbit, cloth: [[0xB08E6A, 0xF7EFE0], [0xF3EFE8, 0xF3D9D4], [0x7C828E, 0xECEEF2], [0x54463F, 0xD8B48E]]) { s, act, beat, _ in
            let a = Beast(leg: [2, 2], body: [7, 6, 4], neck: [-1, 3], head: [5, 4, 4], snout: [1, 2, 2], nose: pink, ears: .long, hops: true, sits: true).draw(&s, act, beat); let low = act == .sit ? 0 : a.z; s.mid(a.back - 2, low + 1, 2, 2, 2, 0xFFFFFF); s.pair(a.back, 2, low, 4, 2, 3, coat) },
        .init(kind: .fox, cloth: [[0xDE6B2C, 0xFBEFD9], [0xC24E2A, 0xF6E2C6], [0xE9EEF2, 0xFFFFFF], [0x514C5C, 0xC9CCD6]]) { s, act, beat, _ in
            let a = Beast(leg: [4, 1], body: [9, 4, 4], neck: [0, 2], head: [4, 6, 4], snout: [3, 2, 2], belly: second, foot: 0x33262A, ear: 0x33262A, ears: .tall, tail: .bushy(8, second), sits: true).draw(&s, act, beat), h = a.head; s.pair(h.x + 1, 2, h.y, 3, 1, 2, second); s.mid(h.x + 4, h.y + 1, 2, 2, 1, coat); s.mid(a.front, a.z, 1, 2, 3, second) },
        .init(kind: .sheep, cloth: [[0xF1EBDC, 0x3B3540], [0xF1EBDC, 0xE5CBAA], [0x5B5057, 0x2C2830], [0xD9C6A6, 0x4A3B35]], builds: 2) { s, act, beat, shorn in
            let a = Beast(leg: [4, 2], body: shorn == 1 ? [10, 6, 5] : [11, 8, 6], neck: [-1, 3], head: [4, 4, 4], snout: [1, 2, 2], foot: ink, face: second, ears: .side, tail: .stub, rams: true).draw(&s, act, beat)
            if shorn == 0 { s.mid(a.back + 1, a.top + 1, 8, 4, 1, coat); s.pair(a.back + 1, 4, a.z + 1, 3, 1, 4, coat); s.pair(a.back + 6, 4, a.z + 2, 3, 1, 3, coat); s.mid(a.head.x - 1, a.head.y + 3, 3, 4, 2, coat) }
            // The tag in its ear blinks: every sheep here is counted.
            s.put(a.head.x, 3, a.head.y + 1, 1, 1, 1, 0xF3CF55, glow: 120) },
        .init(kind: .cow, cloth: [[0xF4EEE2, 0x2F2B33], [0xF4EEE2, 0x9A5A34], [0xB4683A, 0xF0DFC4], [0x3D3436, 0xD8CDBE]]) { s, act, beat, _ in
            let a = Beast(leg: [6, 2], body: [17, 8, 7], neck: [0, 4], head: [5, 6, 5], snout: [2, 4, 3], throat: 4, foot: ink, muzzle: pink, nose: 0xB56A68, ears: .side, tail: .tuft(8), rams: true).draw(&s, act, beat)
            // Blots, no two sides alike.
            for (x, y, z, w, d, h) in [(2, 1, -5, 5, 3, 5), (1, 0, -1, 7, 3, 2), (10, 2, -3, 5, 2, 3), (11, 1, 0, 4, 2, 1), (8, 3, -7, 3, 1, 3), (9, -4, -4, 6, 2, 4), (8, -3, -1, 5, 3, 2), (2, -4, -6, 4, 1, 4)] as [(Float, Float, Float, Float, Float, Float)] { s.put(a.back + x, y, a.top + z, w, d, h, second) }
            s.pair(a.head.x, 2, a.head.y + 2, 4, 1, 3, second); s.pair(a.head.x, 1, a.head.y + 4, 4, 1, 1, second)
            if !s.young { s.pair(a.head.x + 1, 2, a.head.y + 5, 1, 1, 2, 0xC9B48A) }; if act != .rest { s.mid(a.back + 3, a.z - 1, 4, 4, 1, pink) }; s.mid(a.head.x, a.head.y - 1, 2, 2, 2, 0xF0B93A, .metal) },
        // In a hurry it rolls up and lets the street do the rest.
        .init(kind: .armadillo, cloth: [[0xB99A7E, 0x8A6A58], [0x9AA5AE, 0x66717F], [0xC7826A, 0x8C4B45]]) { s, act, beat, _ in
            if act == .run || act == .rest { let r = Float(act == .rest ? 0 : beat & 1); s.mid(-3, 0, 6, 6, 8, coat); s.mid(-4, 1, 8, 6, 6, coat); s.mid(-2, 1, 4, 8, 6, second); for i in 0..<3 { s.mid(-3 + Float(i) * 2 + r, 1, 1, 8, 6, i == 1 ? coat : second) }; for i in 0..<2 { s.mid(-3 + Float(i) * 4 + r, 8, 1, 4, 0.5, second); s.mid(4, 2 + Float(i) * 3 + r, 0.5, 6, 1, second) }; return }
            let a = Beast(leg: [2, 2], body: [10, 6, 4], neck: [0, 0], head: [4, 4, 4], snout: [2, 2, 2], reach: 1, foot: 0xF0CDB4, face: 0xF0CDB4, muzzle: 0xF0CDB4, ear: pink, ears: .tall, tail: .thin(6)).draw(&s, act, beat)
            for i in 0..<4 { s.mid(a.back + 1 + Float(i) * 2, a.z + 1, 1, 6, 3, second); s.mid(a.back + 1 + Float(i) * 2, a.top, 1, 4, 1, second) }; s.mid(a.front - 2, a.z + 1, 2, 8, 3, coat); s.mid(a.back, a.z + 1, 2, 8, 3, coat) },
        .init(kind: .raccoon, cloth: [[0x8B8F99, 0x34323E], [0x9C8671, 0x3E3230], [0xC9C6C0, 0x5C5A66]]) { s, act, beat, _ in
            let a = Beast(leg: [3, 2], body: [10, 6, 4], neck: [0, 2], head: [4, 6, 4], snout: [2, 2, 2], muzzle: cream, ears: .round, tail: .ringed(10, second), sits: true).draw(&s, act, beat)
            s.mid(a.head.x + 1, a.head.y + 2, 3, 6, 1, second); s.pair(a.head.x + 3, 2, a.head.y + 2, 1, 1, 1, 0xFFF4C2, glow: 90); s.mid(a.head.x + 3, a.head.y + 3, 1, 6, 1, cream); s.pair(a.head.x + 1, 2, a.head.y, 3, 1, 2, cream)
            // What it found.
            if act == .eat { s.mid(a.head.x + 5, 0, 2, 2, 3, 0xC8322F, .metal); s.mid(a.head.x + 5, 1, 2, 2, 1, cream) } },
        .init(kind: .wolf, cloth: [[0x7F8795, 0xD9DEE6], [0x3C3D4A, 0x80869A], [0xA88D6C, 0xEADBBE], [0xE6EAF0, 0xB4C3D6]]) { s, act, beat, _ in
            let a = Beast(leg: [6, 2], body: [13, 6, 4], neck: [0, 4], head: [5, 6, 4], snout: [3, 2, 2], throat: 3, reach: 3, belly: second, ears: .tall, tail: .bushy(8, second), sits: true).draw(&s, act, beat)
            s.mid(a.front - 5, a.z + 1, 5, 8, 4, coat); s.mid(a.front - 5, a.top, 5, 6, 2, coat); s.mid(a.front - 1, a.z, 2, 4, 3, second); s.pair(a.head.x + 2, 2, a.head.y, 3, 1, 2, second); if act != .dead, act != .rest { s.pair(a.head.x + 4, 2, a.head.y + 2, 1, 1, 1, 0xFFD23F, glow: 70) } },
        .init(kind: .bear, cloth: [[0x70482E, 0xB98B5E], [0x34303A, 0x8E6F58], [0xEEF0EC, 0xCBD5DA], [0x9B6A3C, 0xE0BC84]]) { s, act, beat, _ in
            if act == .strike { // up on its hind legs, a paw raised
                let d = Float(beat); s.pair(-4, 1, 0, 5, 3, 5, coat); s.pair(0, 1, 0, 3, 3, 1, second); s.mid(-5, 4, 8, 8, 12, coat); s.mid(3, 6, 1, 6, 8, second); s.mid(-2 + d * 2, 16, 6, 6, 6, coat); s.mid(4 + d * 2, 16, 2, 4, 3, second); s.mid(5 + d * 2, 18, 1, 2, 1, ink); s.pair(3 + d * 2, 2, 20, 1, 1, 1, ink); s.pair(-1 + d * 2, 2, 21, 2, 2, 2, coat)
                s.put(1, -6, beat == 0 ? 14 : 8, 6 + d * 2, 3, 3, coat); s.put(7 + d * 2, -6, beat == 0 ? 15 : 8, 1, 3, 2, bone); s.put(1, 3, 10, 5, 3, 3, coat); s.put(6, 3, 10, 1, 3, 2, bone); return }
            let a = Beast(leg: [5, 3], body: [17, 8, 8], neck: [-1, 3], head: [6, 6, 6], snout: [2, 4, 3], throat: 4, ears: .round, tail: .stub, sits: true).draw(&s, act, beat); if act != .sit { s.mid(a.front - 7, a.top, 5, 6, 2, coat) } },
        .init(kind: .rhino, cloth: [[0x8D8F9B, 0x686A78], [0xA79A8D, 0x7C6F68], [0x6F7F8C, 0x4B5865]]) { s, act, beat, _ in
            let a = Beast(leg: [5, 3], body: [20, 10, 9], neck: [-1, 1], head: [8, 6, 6], snout: [2, 6, 4], throat: 5, foot: second, muzzle: coat, nose: 0x51525E, ears: .side, tail: .thin(5), rams: true).draw(&s, act, beat)
            s.mid(a.front - 6, a.z + 1, 1, 10, 8, second); s.mid(a.back + 6, a.z + 1, 1, 10, 8, second); s.mid(a.front - 6, a.top, 4, 8, 2, coat)
            let h = a.head; s.mid(h.x + 8, h.y + 4, 2, 2, 2, bone); s.mid(h.x + 9, h.y + 6, 1, 2, 3, bone); s.mid(h.x + 5, h.y + 6, 2, 2, 2, bone)
            // A bird rides along and reads out the traffic.
            if act != .dead, !s.young { let q: Float = act == .stand && beat == 1 ? 1 : 0; s.put(a.back + 6, -1, a.top + 1, 3, 2, 2, 0x3E9BB5); s.put(a.back + 8, -1, a.top + 3 - q, 2, 2, 2, 0x3E9BB5); s.put(a.back + 10, -1, a.top + 3 - q, 1, 1, 1, 0xF3A03A) } },
        .init(kind: .buffalo, cloth: [[0x5D4334, 0x3A2A28], [0x3B3640, 0x24212B], [0x8A6A4A, 0x543B30]]) { s, act, beat, _ in
            let a = Beast(leg: [5, 2], body: [18, 8, 8], neck: [-1, 2], head: [5, 6, 6], snout: [2, 4, 3], throat: 4, foot: ink, face: second, muzzle: 0x7B6660, ears: .side, tail: .tuft(8), rams: true).draw(&s, act, beat)
            s.mid(a.front - 9, a.z, 9, 10, 9, second); s.mid(a.front - 8, a.top, 7, 8, 3, second); s.mid(a.front - 6, a.top + 3, 4, 4, 1, second); let h = a.head
            if !s.young { s.pair(h.x + 1, 3, h.y + 5, 2, 3, 2, bone); s.pair(h.x + 1, 5, h.y + 7, 2, 1, 2, bone) }; s.mid(h.x + 2, max(0, h.y - 2), 2, 2, 2, second) },
        .init(kind: .hyena, cloth: [[0xC2A272, 0x5A4234], [0x9A8F84, 0x443B3E], [0xD2A65E, 0x7A3E2C]]) { s, act, beat, _ in
            let a = Beast(leg: [5, 2], body: [12, 6, 4], neck: [0, 5], head: [5, 4, 4], snout: [2, 4, 2], throat: 3, reach: 3, ears: .round, tail: .bushy(5, second), sits: true).draw(&s, act, beat)
            s.mid(a.front - 5, a.z + 1, 5, 6, 5, coat); s.mid(a.front - 6, a.top + 1, 5, 2, 2, second); s.mid(a.front - 1, a.top + 2, 3, 2, 1, second); if act != .sit { for (x, z) in [(1, 1), (4, 2), (7, 1), (9, 3)] as [(Float, Float)] { s.mid(a.back + x, a.z + z, 1, 6, 1, second) }; s.pair(a.back + 3, 0, a.top, 1, 1, 1, second) } },
        .init(kind: .alpaca, cloth: [[0xF3E8D2, 0xD8463F], [0xB27B50, 0x3E9BB5], [0x5B4640, 0xF0B93A], [0xD9C9B5, 0x8A4FB0]]) { s, act, beat, _ in
            // Its blanket is woven from old cable, in its family's colours.
            let a = Beast(leg: [6, 2], body: [11, 6, 6], neck: [0, 13], head: [4, 4, 4], snout: [2, 2, 2], throat: 4, foot: 0x574640, muzzle: cream, ear: coat, ears: .tall, tail: .stub).draw(&s, act, beat)
            s.mid(a.head.x - 1, a.head.y + 3, 4, 4, 2, coat); s.mid(a.back + 2, a.top - 4, 6, 8, 5, second); s.mid(a.back + 2, a.top + 1, 6, 6, 1, second); s.mid(a.back + 4, a.top - 4, 2, 8, 5, cream); s.mid(a.back + 4, a.top + 1, 2, 6, 1, cream) },
        // Calm enough to carry fruit all day without noticing.
        .init(kind: .capybara, cloth: [[0xA9743F, 0x74492F], [0x8C6244, 0x573A30], [0xC0925A, 0x85603F]], lacks: []) { s, act, beat, _ in
            let a = Beast(leg: [3, 2], body: [14, 8, 6], neck: [-1, 4], head: [5, 6, 5], snout: [3, 4, 4], throat: 3, reach: 1, ears: .round).draw(&s, act, beat); let h = a.head
            if act != .dead { s.mid(h.x + 1, h.y + 5, 3, 4, 2, 0xF59A2C); s.mid(h.x + 2, h.y + 7, 1, 2, 1, 0x4E9A45) }; if act == .swim { s.float(6) } },
        .init(kind: .goat, cloth: [[0xEFEAE0, 0xBDB4A6], [0x6B5648, 0xD9C2A0], [0x3A3640, 0x9C98A4], [0xC79A63, 0x4B362E]]) { s, act, beat, _ in
            let a = Beast(leg: [5, 2], body: [11, 6, 5], neck: [0, 5], head: [4, 4, 4], snout: [2, 2, 2], throat: 3, foot: 0x3E343A, ears: .side, tail: .stub, rams: true).draw(&s, act, beat), h = a.head
            if s.young { s.pair(h.x + 1, 0, h.y + 4, 1, 1, 1, bone) } else { s.pair(h.x + 1, 1, h.y + 4, 2, 1, 3, 0x7A6452); s.pair(h.x - 1, 1, h.y + 6, 2, 1, 2, 0x7A6452); s.pair(h.x - 2, 1, h.y + 4, 1, 1, 3, 0x5E4B3F); s.mid(h.x + 4, max(0, h.y - 2), 2, 2, 2, second) }; s.mid(a.back + 3, a.top - 3, 4, 6, 3, second)
            // Unplugged for good.
            if act == .eat { s.put(h.x + 5, -1, h.y, 3, 1, 1, 0x3E7BD1); s.put(h.x + 7, -1 + Float(beat), 0, 4, 1, 1, 0x3E7BD1); s.put(h.x + 11, -1, 0, 2, 2, 1, 0xF3CF55) } },
        .init(kind: .boar, cloth: [[0x6A4C3C, 0x3A2B2B], [0x4B4650, 0x28252E], [0x9A6B48, 0x54382C]]) { s, act, beat, _ in
            let a = Beast(leg: [3, 2], body: [13, 6, 6], neck: [-1, 1], head: [6, 6, 5], snout: [3, 4, 3], muzzle: 0xC58C80, nose: 0x7C4A4A, ears: .tall, tail: .thin(3), rams: true).draw(&s, act, beat)
            // Its young wear stripes.
            if s.young { s.pair(a.back, 1, a.top + 1, 12, 1, 1, cream); s.mid(a.back + 1, a.top - 3, 11, 6, 1, cream); return }
            s.mid(a.back + 4, a.top + 1, 8, 2, 2, second); s.mid(a.front - 5, a.top, 5, 6, 1, coat); s.pair(a.head.x + 7, 2, a.head.y + 1, 1, 1, 2, bone) },
        // Stags carry the city's lights in their antlers.
        .init(kind: .deer, cloth: [[0xB8743F, 0xF4E3C4], [0x8E5B3C, 0xE2C9A4], [0xD9B48A, 0xFFF6E4]], builds: 2) { s, act, beat, doe in
            let a = Beast(leg: [8, 1], body: [12, 6, 5], neck: [1, 9], head: [4, 4, 4], snout: [2, 2, 2], throat: 3, reach: 3, belly: second, foot: 0x3E2C2A, ears: .side, tail: .stub).draw(&s, act, beat), h = a.head
            for (x, z) in [(1, 0), (4, 0), (7, 0)] as [(Float, Float)] { s.pair(a.back + x + 1, 1, a.top + z, 1, 1, 1, second); s.mid(a.back + x, a.top - 2, 1, 6, 1, second) }
            if doe == 0, !s.young { s.pair(h.x, 1, h.y + 4, 1, 1, 3, bone); s.pair(h.x - 1, 2, h.y + 6, 1, 2, 1, bone); s.pair(h.x - 1, 4, h.y + 6, 1, 1, 4, bone); s.pair(h.x, 4, h.y + 8, 3, 1, 1, bone); s.pair(h.x - 1, 4, h.y + 10, 1, 1, 1, 0xFFE48A, glow: 200); s.pair(h.x + 3, 4, h.y + 9, 1, 1, 1, 0xFFE48A, glow: 200) } }]

    private static let smallfolk: [Animal] = [
        // Its tail is a network cable. It has never explained this.
        .init(kind: .rat, cloth: [[0x87808C, 0x3FA7B5], [0x5E4B45, 0xE0853A], [0xEFEAE6, 0xE36F8A], [0x3B3843, 0x7BC05A]]) { s, act, beat, _ in
            let a = Beast(leg: [1, 1], body: [7, 6, 4], neck: [0, 0], head: [4, 4, 3], snout: [2, 2, 2], reach: 1, foot: pink, muzzle: coat, ear: pink, nose: pink, ears: .none).draw(&s, act, beat)
            s.pair(a.head.x, 1, a.head.y + 3, 1, 2, 2, pink); s.mid(a.back, a.z, 1, 4, 2, second); s.rope([a.back - 1, 0, 0], [a.back - 7, 2 * a.sway, 0], [2, 1, 1], second); s.put(a.back - 10, 2 * a.sway, 0, 3, 2, 2, cream); s.put(a.back - 11, 2 * a.sway, 0, 1, 2, 1, 0xF0B93A, .metal) },
        .init(kind: .monkey, cloth: [[0x7C5236, 0xD8463F], [0x4A3D3D, 0xF0B93A], [0xB98A52, 0x3E7BD1], [0x8E8A8C, 0x5AA65A]]) { s, act, beat, _ in monkey(&s, act, Float(beat), wave(beat)) },
        .init(kind: .frog, cloth: [[0x5FB04A, 0xE3EDA0], [0x3E8F86, 0xF0C75A], [0xD9632F, 0x3E5FBF], [0x8F7A3C, 0xE8DBA8]], lacks: [], small: { tadpole(&$0, $1, $2) }) { s, act, beat, _ in
            let up: Float = act == .walk ? [0, 3, 4, 0][beat] : act == .run ? [0, 5, 7, 2][beat] : 0, leaps = up > 0, z = up + (act == .strike && beat == 0 ? 0 : 1)
            s.mid(-4, z, 8, 6, 3, coat); s.mid(-3, z, 7, 6, 1, second); s.mid(-2, z + 3, 5, 4, 1, coat); s.pair(1, 1, z + 3, 2, 2, 2, coat); if act != .rest { s.pair(2, 2, z + 4, 1, 1, 1, ink) }; s.mid(4, z, 1, 4, 2, second)
            if leaps || act == .swim { let k: Float = act == .swim && beat & 1 == 0 ? 0 : 3; s.pair(-6 - k, 2, z, 4 + k, 2, 1, coat); s.pair(-8 - k, 3, z, 2, 2, 1, second); s.pair(3, 3, z, 3, 1, 1, coat) } else { s.pair(-5, 3, 0, 5, 2, 3, coat); s.pair(-3, 4, 0, 5, 2, 1, second); s.pair(2, 3, 0, 1, 1, 2, coat); s.pair(2, 3, 0, 2, 2, 1, second) }
            if act == .stand && beat == 1 { s.mid(4, z, 2, 4, 1.5, cream) }; if (act == .strike || act == .eat) && beat == 1 { s.put(4, -1, z + 1, 8, 2, 1, 0xE36F7A); s.put(11, -1, z + 1, 2, 2, 2, 0xE36F7A) }; if act == .swim { s.float(1) } },
        .init(kind: .crocodile, cloth: [[0x5C7F45, 0x38543A], [0x7C7A4E, 0x4C4A38], [0x4B7A78, 0x2C4F56]], lacks: [.run]) { s, act, beat, _ in
            let w = act == .walk || act == .swim ? wave(beat) : 0, z: Float = act == .rest ? 0 : 2, gape: Float = act == .strike ? (beat == 0 ? 4 : 0) : act == .eat ? Float(beat) * 2 : act == .rest ? 2 : 0, dash: Float = act == .strike && beat == 1 ? 3 : 0
            for (i, at) in [(4, -5), (4, 3), (-6, -5), (-6, 3)].enumerated() as EnumeratedSequence<[(Float, Float)]> { let start = s.boxes.count; defer { s.legs.append(start..<s.boxes.count) }; let d = act == .walk ? (i == 0 || i == 3 ? w : -w) * 2 : 0; s.put(at.0 + dash, at.1, z == 0 ? 0 : 1, 3, 2, 2, coat); s.put(at.0 + d + dash, at.1 - (at.1 < 0 ? 1 : 0), 0, 4, 3, 1, coat) }
            s.mid(-8 + dash, z, 17, 8, 3, coat); s.mid(-8 + dash, z, 17, 8, 1, cream); s.mid(-7 + dash, z + 3, 15, 6, 1, coat)
            s.put(-14 + dash, -2 + w, z, 6, 4, 2, coat); s.put(-20 + dash, -1 + w * 2, z, 6, 2, 1, coat); for i in 0..<9 { let x = 6 - Float(i) * 3; if x > -9 { s.pair(x + dash, 1, z + 4, 2, 1, 1, second) } else { s.put(x + dash, -1 + w * (x < -14 ? 2 : 1), z + (x < -14 ? 1 : 2), 2, 2, 1, second) } }
            let h = 9 + dash; s.skull = [h, z]; s.mid(h, z, 5, 6, 3, coat); s.pair(h + 2, 1, z + 3, 2, 2, 2, coat); s.pair(h + 3, 2, z + 4, 1, 1, 1, act == .dead ? ink : 0xF6D34A, glow: act == .dead ? 0 : 80); s.mid(h + 5, z, 8, 4, 1, coat); s.mid(h + 5, z, 7, 2, 1, cream)
            if gape > 0 { s.mid(h + 5, z + 1, 7, 4, 0.5, 0xB8444A); s.mid(h + 4, z + 2, 3, 4, 1 + gape / 2, coat); s.mid(h + 6, z + 1 + gape, 7, 4, 2, coat); for i in 0..<3 { s.pair(h + 6 + Float(i) * 2, 1, z + gape, 1, 1, 1, .init(0xFFFFFF)) } } else { s.mid(h + 5, z + 1, 8, 4, 1, coat); for i in 0..<3 { s.pair(h + 6 + Float(i) * 2, 1, z, 1, 1, 1, 0xFFFFFF) }; s.mid(h + 12, z + 1, 1, 2, 1, second) }; s.pair(h + 11, 0, z + 2 + gape, 1, 1, 1, second)
            if act == .swim { s.float(3) } },
        .init(kind: .snake, cloth: [[0x6FAE4C, 0xF3CF55], [0xC9553A, 0x33262A], [0x4E6FB5, 0xBEE3EC], [0x3A3640, 0xE9A03B]], lacks: [.run, .swim], blood: nil) { s, act, beat, _ in
            // Coiled when still, a travelling bend when it moves.
            let moves = act == .walk || act == .dead, rears = act == .strike || act == .stand; var h = SIMD3<Float>(8, 0, 0)
            if moves { func bend(_ i: Int) -> Float { (3 * sin(Float(i) * 0.8 + Float(act == .dead ? 0 : beat) * .pi / 2)).rounded() }
                h.y = bend(0); for i in 0..<12 { let y = bend(i), next = bend(i + 1), thin = i > 9; s.put(6 - Float(i) * 2, min(y, next) - 1, 0, 2, abs(next - y) + (thin ? 1 : 2), thin ? 1 : 2, i % 3 == 1 ? second : coat) }
            } else { s.mid(-5, 0, 10, 10, 2, coat); s.mid(-3, 2, 7, 6, 2, coat); s.mid(-2, 4, 4, 2, 1, second); for (x, y) in [(-5, -2), (4, 1), (-1, 4), (1, -5)] as [(Float, Float)] { s.put(x, y, 0, x == -5 || x == 4 ? 1 : 3, x == -5 || x == 4 ? 3 : 1, 2, second) }
                s.put(-7, 3, 0, 3, 1, 1, second); let up: Float = rears ? (act == .strike && beat == 1 ? 4 : 8) : 4, ahead: Float = act == .strike ? (beat == 1 ? 8 : -1) : 2; s.rope([1, -1, 3], [ahead, -1, up], [2, 2, 2], coat); h = [ahead + 1, 0, up + 1]; if act == .strike { s.put(ahead - 1, -3, up - 1, 2, 6, 3, second) }; if act == .rest || act == .eat { h = [3, 0, act == .eat ? Float(beat) : 3] } }
            s.skull = [h.x, h.z]; s.put(h.x, h.y - 2, h.z, 4, 4, 2, coat); s.put(h.x + 1, h.y - 1, h.z + 2, 2, 2, 1, coat); s.put(h.x + 3, h.y - 2, h.z + 1, 1, 1, 1, ink); s.put(h.x + 3, h.y + 1, h.z + 1, 1, 1, 1, ink); if act != .rest && act != .dead && beat & 1 == 1 { s.put(h.x + 4, h.y - 1, h.z, 3, 1, 1, 0xE0404A) } }]

    /// Sits up like a small person and runs on its knuckles, in a waistcoat of its own choosing.
    private static func monkey(_ s: inout Clay, _ act: Act, _ beat: Float, _ w: Float) { let fur = coat, vest = second, skin: UInt32 = 0xE7B98E
        func head(_ x: Float, _ z: Float) { s.skull = [x, z]; s.mid(x, z, 5, 6, 5, fur); s.mid(x + 4, z, 2, 4, 3, skin); s.mid(x + 4, z + 3, 1, 6, 1, skin); if act != .rest { s.pair(x + 4, 1, z + 3, 1, 1, 1, ink) }; s.pair(x + 1, 3, z + 2, 1, 1, 2, skin); s.mid(x + 1, z + 5, 3, 2, 1, fur) }
        func tail(_ x: Float, _ z: Float) { s.rope([x, -1, z], [x - 4, -1, z + 1], [2, 1, 1], fur); s.rope([x - 5, -1, z + 1], [x - 5, -1, z + 7], [1, 1, 2], fur); s.put(x - 4, -1, z + 8, 3, 1, 1, fur); s.put(x - 2, -1, z + 6, 1, 1, 2, fur) }
        if act == .walk || act == .run { let r: Float = act == .run ? 3 : 2, hop = act == .run && beat == 2 ? 2 : Float(Int(beat) & 1), z = 5 + hop; for (x, y, k) in [(4, -3, 1), (4, 1, -1), (-5, -3, -1), (-5, 1, 1)] as [(Float, Float, Float)] { let start = s.boxes.count; defer { s.legs.append(start..<s.boxes.count) }; let d = act == .run ? (x > 0 ? w : -w) * r : k * w * r, l: Float = act == .run ? hop : (k * [0, 1, 0, -1][Int(beat)] < 0 ? 1 : 0); s.put(x + (d / 2).rounded(), y, 3, 2, 2, z - 1, fur); s.put(x + d, y, l, 2, 2, 3, fur); s.put(x + d, y, l, 3, 2, 1, skin) }
            s.mid(-6, z, 7, 4, 4, fur); s.mid(-2, z, 7, 6, 5, vest); s.mid(3, z, 2, 2, 5, skin); tail(-7, z + 2); head(5, z + 3); return }
        let up: Float = act == .rest || act == .sit ? 0 : 3, z = up; if up > 0 { s.pair(-2, 1, 0, 2, 2, 4, fur); s.pair(-2, 1, 0, 4, 2, 1, skin) } else { s.pair(0, 1, 0, 5, 2, 2, fur); s.pair(4, 1, 0, 2, 2, 2, skin) }
        s.mid(-3, z, 5, 6, 7, vest); s.mid(1, z + 1, 1.5, 2, 6, skin); s.mid(-3, z, 5, 6, 1, fur); tail(-4, z); head(-2, z + 7)
        switch act { case .strike: let t: Float = beat == 0 ? 6 : 2; s.put(0, -5, z + t, 6, 2, 2, fur); s.put(6, -5, z + t, 2, 2, 2, skin); s.put(0, 3, z + 8 - t, 5, 2, 2, fur); s.put(5, 3, z + 8 - t, 2, 2, 2, skin); if beat == 0 { s.put(6, -5, z + t + 2, 3, 3, 3, 0xF3CF55) }
        case .eat: s.pair(-1, 3, z + 3, 4, 2, 2, fur); s.pair(3, 1, z + 5 + beat, 2, 2, 2, skin); s.mid(4, z + 6 + beat, 2, 2, 4, 0xF3CF55)
        case .stand where beat == 1: s.put(-2, 3, z + 1, 2, 2, 5, fur); s.put(-2, -5, z + 5, 2, 2, 5, fur); s.put(-2, -4, z + 10, 2, 2, 2, skin)
        default: s.pair(-2, 3, z + 1, 2, 2, 5, fur); s.pair(-2, 3, z, 2, 2, 1, skin) } }

    // MARK: Two legs and feathers
    /// Wings out to both sides, `beat` 0 up, 1 and 3 level, 2 down.
    private static func wings(_ s: inout Clay, x: Float, z: Float, half: Float, span: Float, chord: Float, _ beat: Int, _ c: UInt32, _ tip: UInt32) { let rise = Float([1, 0, -1, 0][beat & 3]), n = Int(span / 3)
        for i in 0..<n { let k = Float(i); s.pair(x - (k * 0.7).rounded(), half + k * 3, z + rise * (k + 1) * 2, chord - (i == n - 1 ? 1 : 0), 3, 1, i == n - 1 ? tip : c); if rise != 0 { s.pair(x - (k * 0.7).rounded(), half + k * 3, z + rise * (k + 1) * 2 - (rise > 0 ? 1 : -1), chord - 1, 1, 1, c) } } }
    private static let birds: [Animal] = [
        .init(kind: .hen, cloth: [[0xF5F0E4, 0xD8C9AE], [0xB5622F, 0x6E3426], [0x3A3742, 0x4E7F78], [0xE6B25A, 0xA8642F]], builds: 2, small: { chick(&$0, $1, $2, down: 0xFFD95A, cap: 0xF4C23E, beak: 0xEE8A3A) }) { s, act, beat, cock in
            let w = act == .walk || act == .run ? wave(beat) * 2 : 0, z: Float = act == .rest ? 0 : 3, bob = act == .walk || act == .run ? Float(beat & 1) : 0, yellow: UInt32 = 0xF0A93A
            if z > 0 { for side: Float in [-1, 1] { let start = s.boxes.count, x = -1 - side * w, y: Float = side < 0 ? -2 : 1
                s.put(x, y, 0, 1, 1, 4, yellow); s.put(x, y, 0, 3, 1, 1, yellow); s.legs.append(start..<s.boxes.count) } }
            s.mid(-4, z, 8, 6, 4, coat); s.mid(-3, z + 4, 5, 4, 1, coat); s.mid(3, z + 1, 2, 4, 4, coat); let flaps = act == .run || act == .strike && beat == 0
            if flaps { s.pair(-2, 3, z + 3 + Float(beat & 1), 4, 3, 1, second) } else { s.pair(-3, 3, z + 1, 5, 1, 2, second) }
            if cock == 1 { s.mid(-6, z + 3, 3, 4, 3, second); s.mid(-7, z + 5, 2, 2, 4, second); s.mid(-8, z + 7, 2, 2, 1, 0x3E9BB5) } else { s.mid(-6, z + 3, 3, 4, 2, coat); s.mid(-6, z + 5, 2, 2, 1, second) }
            var h = SIMD2<Float>(3 + bob, z + 5); if act == .eat { h = [5, Float(beat)]; s.mid(3, 1, 3, 2, 4, coat) } else if act == .strike { h = beat == 0 ? [2, z + 6] : [6, z + 3] } else if act == .rest { h.y -= 1 } else if act == .stand && beat == 1 { h.x += 1 }
            s.mid(h.x, h.y, 3, 4, 3, coat); s.mid(h.x + 3, h.y + 1, 1, 2, 1, yellow); s.mid(h.x + 2, h.y, 1.5, 2, 1, 0xD8322F); s.mid(h.x, h.y + 3, 3, 2, cock == 1 ? 2 : 1, 0xD8322F); s.pair(h.x + 2, 1, h.y + 1, 1, 1, 1, ink) },
        // Slides when late. The scarf is its own.
        .init(kind: .penguin, cloth: [[0x2D3550, 0xD8463F], [0x3B3F4C, 0xF0B93A], [0x44607E, 0x5AA65A], [0x2D3550, 0x8A4FB0]], lacks: [], small: { chick(&$0, $1, $2, down: 0xAEB4C2, cap: 0x4A4C5C, beak: 0x3A3642) }) { s, act, beat, _ in let white: UInt32 = 0xF6F4EC, beak: UInt32 = 0xF2992E
            if act == .run || act == .rest || act == .swim { let flap = act == .rest ? 0 : Float(beat & 1); s.mid(-6, 0, 11, 6, 4, coat); s.mid(-5, 0, 11, 6, 1, white); s.mid(-5, 4, 8, 4, 1, coat); s.mid(4, 1, 1, 7, 3, second); s.mid(5, 1, 4, 4, 4, coat); s.mid(7, 1, 2, 4, 2, white); s.mid(9, 2, 2, 2, 1, beak); s.pair(8, 1, 3, 1, 1, 1, ink); s.pair(-2 - flap * 2, 3, 1 + flap, 4, 3, 1, coat); s.pair(-8, 1, 0, 2, 2, 1, beak); if act == .swim { s.float(1) }; return }
            let t = act == .walk ? wave(beat) : 0, lean: Float = act == .strike || act == .eat ? Float(beat) * 2 : 0
            for q: Float in [-1, 1] { let start = s.boxes.count; s.put(-1 - q * t, q < 0 ? -3 : 1, 0, 4, 2, 1, beak); s.legs.append(start..<s.boxes.count) }
            s.mid(-3, 1, 6, 6, 8, coat); s.mid(2, 1, 2, 4, 7, white); s.put(-2 + lean, -2 + t, 9, 5, 4, 5, coat); s.put(1 + lean, -2 + t, 9, 2, 4, 3, white); s.put(3 + lean, -1 + t, 11, 2, 2, 1, beak); s.put(2 + lean, -2 + t, 12, 1, 1, 1, ink); s.put(2 + lean, 1 + t, 12, 1, 1, 1, ink)
            s.mid(-3, 8, 7, 8, 1, second); s.put(3, 1, 4, 1.5, 2, 4, second); let out = act == .stand && beat == 1 || act == .strike; s.pair(-2, out ? 4 : 3, out ? 5 : 3, 3, out ? 3 : 1, out ? 1 : 5, coat) },
        .init(kind: .ostrich, cloth: [[0x2F2C38, 0xF4F0E6], [0x7A6656, 0xE6D8C0], [0x4A4F63, 0xF3C6CF]]) { s, act, beat, _ in let skin: UInt32 = 0xE5A58C, moves = act == .walk || act == .run
            let r: Float = act == .run ? 4 : 2, w = moves ? wave(beat) * r : 0, sit = act == .rest, z: Float = sit ? 0 : 10 + (moves ? Float(beat & 1) : 0)
            if !sit { for (y, d, l) in [(-2, w, moves && beat == 3 ? 2 : 0), (1, -w, moves && beat == 1 ? 2 : 0)] as [(Float, Float, Float)] { let start = s.boxes.count; defer { s.legs.append(start..<s.boxes.count) }; s.put((d / 2).rounded() - 1, y, 5, 1, 1, z - 4, skin); s.put(min(d, (d / 2).rounded()) - 1, y, max(l, 4), abs(d - (d / 2).rounded()) + 1, 1, 1, skin); s.put(d - 1, y, l, 1, 1, 5, skin); s.put(d - 1, y, l, 3, 1, 1, 0x8C6A60) } }
            s.mid(-6, z, 11, 8, 6, coat); s.mid(-5, z + 6, 9, 6, 1, coat); s.mid(-9, z + 3, 4, 6, 4, second); let flap = act == .run || act == .strike; s.pair(-4, 4, z + (flap ? 3 : 1), 7, flap ? 3 : 1, flap ? 1 : 4, second)
            var h = SIMD2<Float>(7, z + 15); if act == .eat { h = [10, Float(beat)] } else if act == .strike { h = beat == 0 ? [5, z + 16] : [12, z + 8] } else if act == .run { h = [9, z + 12] } else if sit { h = [6, 9] } else if beat == 1 { h.x += 1 }
            s.skull = h; s.rope([3, -1, z + 4], [h.x, -1, h.y], [2, 2, 2], skin); s.mid(h.x, h.y, 4, 4, 3, skin); s.mid(h.x, h.y + 3, 2, 2, 1, coat); s.mid(h.x + 4, h.y, 2, 2, 1, 0xF2992E); s.pair(h.x + 2, 1, h.y + 1, 1, 1, 1, ink) },
        // One in two has found something shiny.
        .init(kind: .crow, cloth: [[0x2C2B3A, 0x4B4E72], [0x37343C, 0x6D6A78], [0x232A3A, 0x3C6E78]], builds: 2) { s, act, beat, finder in let flies = act == .run, z: Float = flies ? 14 + Float([0, 1, 2, 1][beat]) : act == .rest ? 0 : 2 + (act == .walk ? [0, 2, 1, 0][beat] : 0)
            if !flies && act != .rest { let l: Float = act == .walk && z > 2 ? z - 2 : 0; s.pair(-1, 1, l, 1, 1, 3, 0x59545E); s.pair(-1, 1, l, 3, 1, 1, 0x59545E) }
            s.mid(-4, z, 8, 4, 3, coat); s.mid(-3, z + 3, 6, 2, 1, coat); s.mid(-8, z + (flies ? 1 : 0), 4, flies ? 4 : 2, 1, second); if flies { wings(&s, x: -3, z: z + 2, half: 2, span: 9, chord: 5, beat, coat, second) } else { let open = act == .strike && beat == 0; s.pair(-5, 2, z + (open ? 3 : 1), 7, open ? 4 : 1, open ? 1 : 2, second) }
            let tall = !flies && act != .rest; if tall { s.mid(0, z + 2, 4, 4, 3, coat) }
            var h = SIMD2<Float>(tall ? 2 : 3, z + (tall ? 4 : 2)); if act == .eat { h = [4, Float(beat)] } else if act == .strike && beat == 1 { h = [6, z + 1] } else if act == .stand && beat == 1 { h.y += 1 }; s.skull = h
            s.mid(h.x, h.y, 4, 4, 4, coat); s.mid(h.x + 4, h.y + 1, 3, 2, 1, 0x8A8590); s.mid(h.x + 4, h.y + 2, 2, 2, 1, 0x8A8590); if act != .rest { s.pair(h.x + 3, 1, h.y + 2, 1, 1, 1, 0xFFF6DC) }; if finder == 1 && act != .dead && !s.young { s.mid(h.x + 6, max(0, h.y - 1), 2, 2, 2, 0xFFD95A, .metal, glow: 140) } }]

    // MARK: Shells and many legs
    private static let shelled: [Animal] = [
        .init(kind: .crab, cloth: [[0xE0533A, 0xF6B08A], [0x3F8FB0, 0xBFE4E6], [0xE8A23C, 0xFBE3A6], [0x7A4FA0, 0xE3B4DC]], lacks: [.run, .swim], falls: .back, blood: 0x5F9FC9) { s, act, beat, _ in let w = act == .walk ? beat : 0, z: Float = act == .rest ? 0 : 2
            for i in 0..<3 { let k = Float((i + w) & 1), x = Float(i) * 2 - 3; s.pair(x, 5, z == 0 ? 0 : 1 + k, 1, 2, 1, coat)
                for side: Float in [-1, 1] { let start = s.boxes.count, dx = act == .walk ? wave(beat) * side * (i & 1 == 0 ? 1 : -1) : 0
                    s.put(x + dx, side < 0 ? -8 : 7, 0, 1, 1, z == 0 ? 1 : 2, coat); s.legs.append(start..<s.boxes.count) } }
            s.mid(-4, z, 6, 10, 3, coat); s.mid(-3, z + 3, 4, 8, 1, coat); s.mid(-4, z, 6, 10, 1, second); s.pair(-1, 2, z + 3.5, 1, 1, 1, second); s.pair(1, 2, z + 3, 1, 1, 3, coat); s.pair(1, 2, z + 5, 1, 1, 2, ink)
            let up: Float = act == .strike ? (beat == 0 ? 4 : -1) : act == .stand && beat == 1 ? 2 : act == .eat ? Float(beat) : 0, out: Float = act == .strike && beat == 1 ? 3 : 0
            // One claw is always the big one.
            s.put(2, 4, z, 4 + out, 1, 2, coat); s.put(5 + out, 3, z + up, 3, 6, 4, coat); s.put(8 + out, 3, z + up, 3, 2, 3, coat); s.put(8 + out, 7, z + up, 3, 2, 4, coat); s.put(10 + out, 3, z + up, 1, 2, 3, second); s.put(10 + out, 7, z + up, 1, 2, 4, second)
            s.put(2, -5, z, 4, 1, 2, coat); s.put(5, -7, z + 1, 2, 4, 3, coat); s.put(7, -7, z + 1, 2, 1, 3, coat); s.put(7, -4, z + 1, 2, 1, 3, coat); s.put(8, -7, z + 1, 1, 1, 3, second); s.put(8, -4, z + 1, 1, 1, 3, second) },
        .init(kind: .scorpion, cloth: [[0xC08B3C, 0x7A4A2A], [0x3A3444, 0x6E4F8E], [0xB04A32, 0x5E2430]], lacks: [.run, .swim], falls: .back, blood: 0x5F9FC9) { s, act, beat, _ in let w = act == .walk ? beat : 0, z: Float = act == .rest ? 0 : 1
            for i in 0..<4 { let k = Float((i + w) & 1), x = Float(i) * 2 - 4; s.pair(x, 3, z + (z > 0 ? k : 0), 1, 2, 1, coat)
                for side: Float in [-1, 1] { let start = s.boxes.count, dx = act == .walk ? wave(beat) * side * (i & 1 == 0 ? 1 : -1) : 0
                    s.put(x + dx, side < 0 ? -7 : 5, 0, 1, 2, z + 1, coat); s.legs.append(start..<s.boxes.count) } }
            s.mid(-5, z, 10, 6, 3, coat); for i in 0..<3 { s.mid(-4 + Float(i) * 3, z, 1, 6, 3.5, second) }; s.pair(4, 1, z + 2, 1.5, 1, 1, ink); let hit = act == .strike && beat == 1
            let path: [SIMD3<Float>] = act == .rest || act == .dead ? [[-7, -1, 0], [-9, 0, 0], [-10, 2, 0], [-9, 4, 0], [-7, 5, 0]] : hit ? [[-7, -1, 3], [-7, -1, 6], [-5, -1, 9], [-1, -1, 10], [3, -1, 9]] : [[-7, -1, 2], [-9, -1, 5], [-9, -1, 8], [-7, -1, 11], [-4, -1, 12]]
            for (i, p) in path.enumerated() { s.put(p.x, p.y, p.z, 3, 2, 3, i & 1 == 0 ? coat : second) }; let e = path[4]; s.put(e.x + 3, e.y, max(0, e.z - 1), hit ? 4 : 1, 2, 2, 0x8BE36B, glow: 150)
            let snap: Float = act == .eat || act == .stand ? Float(beat) : hit ? 2 : 0; s.pair(5, 3, z, 3, 1, 2, coat); s.pair(7 + snap, 3, z, 4, 3, 2, coat); s.pair(11 + snap, 3, z, 2, 1, 2, second); s.pair(11 + snap, 5, z, 2, 1, 2, second) },
        // Old ones have a garden growing on them, and a lamp for whoever tends it.
        .init(kind: .turtle, cloth: [[0x7FA45A, 0x5F4A38], [0xB39A5C, 0x44603E], [0x6B9A9C, 0x3F4A66]], builds: 2, lacks: [.run], falls: .back) { s, act, beat, old in let w = act == .walk ? wave(beat) : 0, hides = act == .rest, z: Float = hides ? 0 : 2
            if act == .swim { let f = wave(beat); s.pair(3 + f, 5, 1, 3, 5, 1, coat); s.pair(-6, 4, 1, 3, 3, 1, coat) } else if !hides { for (x, y, k) in [(4, -5, 1), (4, 3, -1), (-6, -5, -1), (-6, 3, 1)] as [(Float, Float, Float)] { let start = s.boxes.count; defer { s.legs.append(start..<s.boxes.count) }; s.put(x + k * w, y, k * [0, 1, 0, -1][act == .walk ? beat : 0] > 0 ? 1 : 0, 3, 2, 3, coat) } }
            s.mid(-6, z, 12, 10, 2, cream); s.mid(-6, z + 1, 12, 10, 2, second); s.mid(-5, z + 3, 10, 8, 2, second); s.mid(-3, z + 5, 6, 6, 1, second); for (x, y) in [(-4, 1), (-1, 1), (2, 1)] as [(Float, Float)] { s.pair(x, y, z + (x == 2 ? 4.5 : 5.5), 2, 2, 1, coat) }; s.pair(-4, 4, z + 3, 2, 1, 1, coat); s.pair(1, 4, z + 3, 2, 1, 1, coat)
            if old == 1, !s.young { s.put(-3, -3, z + 6, 5, 4, 1, 0x5FA04A, .foliage); s.put(-3, 0, z + 6, 3, 3, 2, 0x7DBB57, .foliage); s.put(0, -3, z + 7, 1, 1, 3, 0x8A5A3C, .wood); s.put(-1, -4, z + 10, 3, 3, 2, 0x4E9A45, .foliage); if act != .dead { s.put(2, 1, z + 5, 1, 1, 3, 0x5B5266); s.put(2, 1, z + 8, 1, 1, 1, 0xFFDF7A, glow: 220) } }
            if hides { s.mid(5, 1, 2, 4, 2, coat); return }; s.mid(-8, z, 2, 2, 1, coat); let out: Float = act == .strike ? (beat == 1 ? 4 : 0) : act == .stand ? Float(beat) : 1, hz: Float = act == .eat ? Float(beat) : z + 1; s.mid(5, max(0, hz - (act == .eat ? 0 : 1)), 2 + out, 2, 2, coat); s.skull = [6 + out, hz]; s.mid(6 + out, hz, 4, 4, 3, coat); s.pair(9 + out, 1, hz + 1, 1, 1, 1, ink); if act == .swim { s.float(1) } },
        // Its wing cases are two halves of a green board, and the lamps still work.
        .init(kind: .beetle, cloth: [[0x2F8F6B, 0xF0B93A], [0x3E5FBF, 0xBFE4E6], [0xB0303A, 0xF6C08A], [0x6A3F9A, 0x8BE3C0]], lacks: [.run, .swim], falls: .back, blood: 0x9BD45A, small: { grub(&$0, $1, $2, 0xF1E3C4, 0xE2CDA4, horn: 0x8A4A2C) }) { s, act, beat, _ in let w = act == .walk ? beat : 0, z: Float = act == .rest ? 0 : 1, dark: UInt32 = 0x2B2833
            for i in 0..<3 { let k = Float((i + w) & 1), x = Float(i) * 3 - 4; s.pair(x, 4, z, 1, 2, 1, dark)
                for side: Float in [-1, 1] { let start = s.boxes.count, dx = act == .walk ? wave(beat) * side * (i & 1 == 0 ? 1 : -1) : 0
                    s.put(x + dx, side < 0 ? -7 : 5, 0, 1, 2, 1 + z, dark); s.legs.append(start..<s.boxes.count) } }
            s.mid(-6, z, 9, 8, 2, dark); s.mid(-5, z, 7, 6, 1, second); s.mid(-6, z + 1, 8, 8, 3, coat); s.mid(-5, z + 4, 6, 6, 1, coat); s.mid(-6, z + 1, 8, 1, 4.5, dark); s.pair(-4, 2, z + 4, 3, 1, 1.5, second); s.pair(-2, 1, z + 4, 1, 2, 1.5, second); if act != .dead { s.put(-5, 2, z + 4, 1, 1, 1, 0x9BFF8A, glow: act == .stand && beat == 1 ? 60 : 220); s.put(0, -3, z + 4, 1, 1, 1, 0xFF8A6A, glow: act == .stand && beat == 1 ? 220 : 60) }
            let h: Float = act == .strike ? (beat == 1 ? 2 : -1) : 0, u: Float = act == .strike && beat == 1 ? 2 : act == .eat ? -Float(1 - beat) : 0; s.mid(2, z, 2, 6, 3, dark); s.mid(4 + h, z, 2, 4, 2, dark); s.pair(5 + h, 1, z + 1, 1, 1, 1, 0xF1EDE0); s.mid(5 + h, z + 2 + u, 3, 2, 1, dark); s.mid(8 + h, z + 2 + u, 1, 2, 3, dark) },
        .init(kind: .grasshopper, cloth: [[0x8CC34B, 0xD9E88A], [0xC9A24A, 0xF0DDA0], [0x4FA88A, 0xE8A23C]], lacks: [.swim], blood: 0x9BD45A) { s, act, beat, _ in let up: Float = act == .run ? [0, 8, 12, 5][beat] : act == .walk ? [0, 2, 3, 1][beat] : 0, z = up + (act == .rest ? 0 : 2), flies = up > 4
            s.mid(-6, z, 10, 2, 2, coat); s.mid(-1, z, 4, 4, 3, coat); s.mid(3, z + 1, 3, 4, 3, coat); s.pair(5, 1, z + 3, 1, 1, 1, ink); s.pair(6, 0, z + 4, 1, 1, 1, second); s.pair(7, 1, z + 5, 2, 1, 1, second); s.mid(-7, z + 2, 8, 2, 1, second)
            if flies { s.pair(-4, 1, z + 3, 5, 5, 1, second); s.pair(-8, 2, z - 1, 6, 1, 1, coat); s.pair(-12, 2, z - 2, 4, 1, 1, coat) } else { let k: Float = act == .strike && beat == 1 ? 2 : 0; for i in 0..<4 { let t = Float(i); s.pair(-1 - (t * 1.5).rounded(), 2, z + 1 + t, 2, 1, 2, coat) }; s.pair(-7 - k, 3, max(0, up), 1, 1, z + 4 - up, coat); s.pair(-8 - k, 3, up, 3, 1, 1, second); s.pair(1, 2, up, 1, 1, z - up + 1, coat); s.pair(3, 2, up, 1, 1, z - up + 1, coat) }
            if act == .eat { s.mid(6, 0, 3 - Float(beat), 2, 3, 0x4E9A45, .foliage) } }]

    // MARK: Wings
    /// Settled on the ground or in the air above its place: small wings are a blur, two frames of them.
    private static func buzz(_ s: inout Clay, _ act: Act, _ beat: Int, high: Float) -> (z: Float, up: Bool, flies: Bool) { let flies = act == .walk || act == .run || act == .strike; return (flies ? high + [0, 1, 2, 1][beat & 3] : act == .rest || act == .dead ? 0 : 1, beat & 1 == 0, flies) }
    private static let winged: [Animal] = [
        .init(kind: .bee, cloth: [[0xF4B82E, 0x33262A], [0xF7D774, 0x5A3A2C], [0xE8842E, 0x2B2833]], lacks: [.run, .swim], falls: .back, blood: 0xF0B93A, small: { grub(&$0, $1, $2, cream, coat) }) { s, act, beat, _ in let a = buzz(&s, act, beat, high: 9), z = a.z, dive: Float = act == .strike ? Float(beat) * -3 : 0, y = z + dive
            s.mid(-5, y, 6, 6, 5, coat); s.mid(-6, y + 1, 1, 4, 3, second); s.mid(-4, y, 1, 6, 5, second); s.mid(-2, y, 1, 6, 5, second); s.mid(1, y + 1, 3, 4, 4, 0xFBE2A0); s.mid(4, y + 1, 2, 4, 3, second); s.pair(5, 1, y + 2, 1.5, 1, 1, 0xFFFFFF); s.pair(5, 1, y + 4, 2, 1, 1, second); s.mid(-8, y + 2, 2, 2, 1, ink)
            let glass: UInt32 = 0xDDF3FA; if a.flies { s.pair(-2, 2, y + 5 + (a.up ? 2 : 0), 4, 2, 1, glass); s.pair(-3, 4, y + 5 + (a.up ? 3 : 0), 4, 3, 1, glass) } else { s.pair(-5, 1, y + 5, 6, 2, act == .stand && beat == 1 ? 2 : 1, glass) }; if !a.flies && act != .rest { for i in 0..<3 { s.pair(-3 + Float(i) * 2, 2, 0, 1, 1, 1, second) } }; if act == .dead { for i in 0..<3 { s.pair(-3 + Float(i) * 2, 1, -2, 1, 1, 2, second) } } },
        .init(kind: .butterfly, cloth: [[0xF08A3A, 0x33262A], [0x4FA6E0, 0x263F80], [0xF3E27A, 0x7A8F3A], [0xE57FB5, 0x6A3F9A], [0xF4F1E6, 0x5FC9D6]], lacks: [.run, .swim], blood: 0x9BD45A, small: { grub(&$0, $1, $2, coat, second, feet: ink, horn: 0x33262A) }) { s, act, beat, _ in let a = buzz(&s, act, beat, high: 11), z = a.z, open = a.flies ? [2, 1, 0, 1][beat] : act == .rest ? 2 : act == .dead ? 1 : beat == 1 ? 1 : 2
            s.mid(-4, z, 8, 2, 2, 0x33262A); s.pair(4, 0, z + 2, 2, 1, 1, 0x33262A); s.pair(6, 1, z + 3, 1, 1, 1, 0x33262A); if !a.flies && act != .rest { s.pair(-1, 0, 0, 1, 1, 1, 0x33262A); s.pair(2, 0, 0, 1, 1, 1, 0x33262A) }
            switch open { case 0: s.pair(-1, 1, z, 6, 4, 1, coat); s.pair(0, 5, z - 1, 6, 4, 1, coat); s.pair(0, 8, z - 1, 5, 1, 1.5, second); s.pair(-6, 1, z, 5, 5, 1, coat); s.pair(-6, 5, z - 1, 4, 1, 1.5, second); s.pair(2, 5, z - 1, 2, 2, 1.5, cream)
            case 1: s.pair(-1, 1, z + 2, 6, 5, 1, coat); s.pair(0, 6, z + 3, 6, 3, 1, coat); s.pair(0, 9, z + 3, 5, 1, 1, second); s.pair(5, 5, z + 3, 1, 4, 1, second); s.pair(-6, 1, z + 2, 5, 5, 1, coat); s.pair(-6, 6, z + 2, 4, 1, 1, second); s.pair(-5, 3, z + 2.5, 2, 2, 1, second); s.pair(2, 6, z + 3.5, 2, 2, 1, cream)
            default: s.pair(-1, 0, z + 2, 6, 1, 6, coat); s.pair(-1, 0, z + 8, 7, 1, 1, second); s.pair(5, 0, z + 5, 1, 1, 3, second); s.pair(-6, 0, z + 2, 5, 1, 4, coat); s.pair(-7, 0, z + 2, 1, 1, 4, second); s.pair(1, 0.5, z + 5, 2, 1, 2, cream) } },
        .init(kind: .fly, cloth: [[0x3F4654, 0x3FA79A], [0x33303A, 0x7A5FC0], [0x4A5238, 0xA7B84A]], lacks: [.run, .swim], falls: .back, blood: 0x9BD45A, small: { grub(&$0, $1, $2, 0xF3EEDC, 0xE0D8C0) }) { s, act, beat, _ in let a = buzz(&s, act, beat, high: 8), z = a.z, y = z + (act == .strike ? Float(beat) * -2 : 0)
            s.mid(-5, y, 5, 4, 3, second); s.mid(-4, y + 3, 3, 2, 1, second); s.mid(0, y, 3, 4, 4, coat); s.mid(3, y, 2, 4, 3, coat); s.pair(3, 1, y + 1, 2.5, 2, 3, 0xD0342F); let glass: UInt32 = 0xD5DEE6
            if a.flies { s.pair(-2, 2, y + 4 + (a.up ? 1 : 0), 3, 2, 1, glass); s.pair(-4, 4, y + 4 + (a.up ? 2 : -1), 4, 3, 1, glass) } else { s.pair(-6, 1, y + 3, 7, 2, 1, glass) }; if act != .rest { for i in 0..<3 { let x = Float(i) * 2 - 2; s.pair(x, 2, y - 1, 1, 2, 2, ink); s.pair(x, 4, y - 1, 1, 1, 1, ink) } }; if act == .stand && beat == 1 || act == .eat { s.mid(5, beat == 1 ? 1 : 0, 2, 2, 1, ink) } },
        // Hangs its coat about itself by day; at night the eyes are two lamps.
        .init(kind: .bat, cloth: [[0x5A4A66, 0x8E5F7E], [0x4A3B36, 0x8A5F4C], [0x3B4660, 0x6A7FA8]], lacks: [.swim]) { s, act, beat, _ in let flies = act == .walk || act == .run || act == .strike, z: Float = flies ? 13 + [0, 1, 2, 1][beat] - (act == .strike ? Float(beat) * 4 : 0) : 0, lamp: UInt32 = 0xFFD95A
            if flies { s.skull = [1, z + 1]; s.mid(-4, z, 6, 4, 4, coat); s.mid(1, z + 1, 4, 4, 4, coat); s.pair(1, 1, z + 5, 1, 1, 3, coat); s.pair(2, 1, z + 5, 1, 1, 2, pink); s.pair(4, 1, z + 3, 1.5, 1, 1, lamp, glow: 160); s.pair(4, 0, z + 1, 1.5, 1, 1, 0xFFFFFF); let k = act == .run ? beat : (beat + 1) & 3; wings(&s, x: -2, z: z + 3, half: 2, span: 9, chord: 6, k, second, coat); for i in 0..<2 { let r = Float([1, 0, -1, 0][k]); s.pair(3 - Float(i), 3 + Float(i) * 3, z + 3 + r * (Float(i) + 1) * 2, 1, 3, 1, coat) }
            } else { let up: Float = act == .stand && beat == 1 ? 1 : 0; s.pair(-1, 1, 0, 2, 1, 1, ink); s.mid(-2, 1, 4, 4, 5, coat); s.pair(-3, 2 + up, 1, 5, 2, 6, second); s.pair(-3, 2 + up, 7, 2, 1, 2, coat); let h: Float = act == .eat ? 5 - Float(beat) : 6; s.skull = [-2, h]; s.mid(-2, h, 5, 6, 5, coat); s.pair(-1, 1, h + 5, 2, 2, 2, coat); s.pair(-1, 2, h + 7, 1, 1, 1, coat); s.pair(0, 1, h + 5, 1, 1, 2, pink); s.mid(3, h, 1, 4, 2, second); s.pair(3, 1, h - 1, 1, 1, 1, 0xFFFFFF); if act != .rest { s.pair(2, 1, h + 2, 1, 2, 1, act == .dead ? ink : lamp, glow: 160) } } }]

    // MARK: Water
    private static let swimmers: [Animal] = [
        .init(kind: .koi, cloth: [[0xF7F1E4, 0xE8502E], [0xF3A92E, 0xFBE6B0], [0x2F3242, 0xE8502E], [0xE8502E, 0xF7F1E4], [0xDCE6EE, 0x3E5FBF]], lacks: [.run]) { s, act, beat, _ in let w = act == .rest || act == .dead ? 0 : act == .stand ? Float(beat) : wave(beat)
            let k: Float = act == .stand ? 0 : w; s.mid(-3, 0, 9, 4, 3, coat); s.mid(-2, 3, 6, 2, 1, coat); s.mid(6, 0, 2, 4, 2, coat); s.pair(7, 1, 1, 1.5, 1, 1, ink); s.mid(-1, 1, 3, 4, 3, second); s.mid(4, 1, 2, 4, 2, second); s.put(-6, -1 + k, 0, 3, 2, 3, coat); s.put(-10, -1 - w, 0, 4, 2, 2, second); s.put(-12, -2 - 2 * w, 0, 3, 4, 1, coat); s.pair(2, 2, 0, 2, 3 - abs(w), 1, cream); s.mid(-2, 4, 3, 1, 1, second)
            if act == .eat || act == .strike { s.mid(8, beat == 1 ? 2 : 1, 1, 2, 1, pink) }; if act != .dead { s.float(act == .rest ? 1 : 0) } },
        // Comes out of the water to say something, and it is always the same thing.
        .init(kind: .piranha, cloth: [[0x4B6A7A, 0xD8412F], [0x3E4A3E, 0xE8892E], [0x5F4E86, 0xE86FA0]], lacks: [.run]) { s, act, beat, _ in let w = act == .rest || act == .dead ? 0 : act == .stand ? Float(beat) : wave(beat), leap: Float = act == .strike ? (beat == 0 ? 3 : 8) : act == .walk ? [0, 1, 3, 1][beat] : 0, z = leap, wide = act == .strike && beat == 0 || act == .eat && beat == 1 || act == .stand && beat == 1
            s.mid(-4, z, 8, 4, 6, coat); s.mid(-4, z, 8, 4, 2, second); s.mid(-3, z + 6, 5, 2, 1, coat); s.mid(-2, z + 7, 3, 2, 2, second); s.put(-6, -1 + w, z + 2, 2, 2, 2, coat); s.put(-9, -1 - w, z + 1, 3, 2, 5, second); s.pair(0, 2, z + 1, 2, 1 + abs(w), 1, second)
            s.mid(4, z + 3, 3, 4, 3, coat); s.mid(4, z + (wide ? 0 : 1), 4, 4, 1, second); s.mid(4, z + (wide ? 1 : 2), 3, 4, wide ? 2 : 1, 0x5A1F2A); for i in 0..<2 { s.pair(5 + Float(i) * 2, 1, z + (wide ? 1 : 2), 1, 1, 1, 0xFFFFFF) }; s.pair(4, 1, z + 4, 2, 1, 2, 0xF6E04A, glow: 90); s.pair(5, 1, z + 4, 1, 1, 1, ink)
            if act != .dead { s.float(act == .rest ? 1 : 0) } },
        .init(kind: .seal, cloth: [[0x7F8C9C, 0xC9D3DC], [0x4C4A56, 0x8D8794], [0xF3F1EA, 0xDCE4EA], [0x9C8468, 0xDCC7A4]], lacks: [.run], small: { pup(&$0, $1, $2) }) { s, act, beat, _ in let b = act == .walk ? [0, 1, 2, 1][beat] as Float : 0, out = act == .walk ? wave(beat) : 0, low = act == .rest || act == .swim || act == .eat, h: Float = low ? 3 : act == .strike && beat == 1 ? 4 : 7
            s.mid(-6, b, 11, 8, 4, coat); s.mid(-5, b + 4, 9, 6, 1, coat); s.mid(-5, b, 10, 8, 1, second); s.mid(-10 + b, 0, 5, 4, 3, coat); let kick = act == .swim ? wave(beat) : 0; s.pair(-14 + b, 0, act == .stand && beat == 1 ? 2 : 0, 4, 3 + abs(kick), 1, second); s.pair(1 + out * 2, 4, 0, 4, 4, 1, second); s.pair(1, 3, 1, 3, 2, 2, coat)
            let x: Float = act == .strike ? (beat == 1 ? 8 : 3) : low ? 5 : 4; if !low { s.mid(2, 3 + b, 5, 6, h - 1, coat) }; s.mid(x, h + b, 5, 6, 5, coat); s.mid(x + 5, h + b, 2, 4, 2, second); s.mid(x + 6, h + b + 1, 1.5, 2, 1, ink); if act != .rest { s.pair(x + 4, 2, h + b + 3, 1.5, 1, 1, ink) } else { s.pair(x + 4, 2, h + b + 2, 1.5, 1, 0.5, ink) }
            // Balancing somebody's lost ball.
            if act == .stand { s.mid(x + 4, h + 5 + Float(beat) * 2, 4, 4, 4, 0xD8463F); s.mid(x + 4, h + 6 + Float(beat) * 2, 4, 4, 1, cream) } }]
}

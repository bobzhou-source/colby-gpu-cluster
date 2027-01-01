import simd
import VoxelEngine
import WorldSim

/// The peoples of the God Box and their boats. Texels, 36 to a world unit, a townsperson stands 24 tall; all face +x, left is -y, feet at 0.
/// One rig moves everybody: a people is its proportions, a head, whatever grows on its back, and how it dresses. The table of the peoples is in FiguresFolk.swift.
/// What somebody wears is the high byte of `look`, see `Wear`; there are far more outfits than are ever seen, so a figure is only made when it is first worn, see `define`.
enum FiguresPeoples {
    /// The plainest outfit of everyone, so that nobody is ever invisible, and the boats.
    static let models: [SceneChange] = folk.flatMap { define($0.kind, look: 0) }
    static let costumes: [CrowdCostume] = folk.flatMap(costumes) + boats.flatMap(\.costumes)
    static let byKind: [BodyKind: Folk] = Dictionary(uniqueKeysWithValues: folk.map { ($0.kind, $0) })
    static func dresses(_ kind: BodyKind) -> Bool { kind == .civilian || byKind[kind] != nil }

    // MARK: Outfits
    enum Weapon: Int, CaseIterable { case none, sword, axe, hammer, spear, bow, staff, horn }
    enum Tool: Int, CaseIterable { case pick, hoe, axe, hammer, rod, broom }
    enum Dress: Int { case plain, child, leader, armour, crown }
    struct Wear: Equatable { var dress = Dress.plain, style = 0, weapon = Weapon.none, tool: Tool? = nil
        static let styles = 4
        /// The place in this list is the high byte of `look`.
        static let all: [Wear] = (0..<styles).map { Wear(style: $0) } + (0..<2).map { Wear(dress: .child, style: $0) } + (0..<2).map { Wear(dress: .leader, style: $0) } + (0..<styles).flatMap { s in Tool.allCases.map { Wear(style: s, tool: $0) } }
            + [Dress.plain, .armour, .crown].flatMap { d in Weapon.allCases.filter { d != .plain || $0 != .none }.map { Wear(dress: d, weapon: $0) } } + [Wear(dress: .crown, style: 1)]
        var byte: UInt8 { UInt8(Self.all.firstIndex(of: self) ?? 0) }
        init(dress: Dress = .plain, style: Int = 0, weapon: Weapon = .none, tool: Tool? = nil) { (self.dress, self.style, self.weapon, self.tool) = (dress, style, weapon, tool) } }

    /// What a figure is doing. Every act has its own frames; several postures share one.
    enum Act: String, CaseIterable { case stand, walk, run, strike, aim, work, carry, sit, sleep, dead, down, stagger, crawl, kneel, climb
        var frames: Int { switch self { case .walk, .run, .carry: 4; case .stand, .strike, .work: 3; case .dead, .down, .crawl, .kneel, .climb: 2; default: 1 } }
        var postures: [Posture] { switch self { case .stand: [.standing]; case .walk: [.walking, .wading]; case .run: [.running]; case .strike: [.striking]; case .aim: [.aiming]; case .work: [.working]; case .carry: [.carrying]; case .sit: [.seated]; case .sleep: [.sleeping]
            case .dead: [.dead]; case .down: [.down, .pinned]; case .stagger: [.staggered, .grabbed]; case .crawl: [.crawling]; case .kneel: [.rising, .feeding]; case .climb: [.climbing, .scrambling] } }
        var lies: Bool { self == .dead || self == .down || self == .sleep || self == .crawl }
        /// Whether what is in the hand is seen.
        var shows: Bool { switch self { case .stand, .walk, .run, .strike, .aim: true; default: false } }
        /// The order the frames are shown in: a tool goes up as it came down, and few stand with a hand on the hip.
        var order: [Int] { switch self { case .work: [0, 1, 2, 2, 1]; case .stand: [0, 0, 1, 0, 2, 0, 0, 1]; case .strike: [0, 1, 2, 2]; default: Array(0..<frames) } } }

    /// Many outfits look alike in many postures: who sleeps shows no weapon. They share a figure, and so its name and its memory.
    static func name(_ p: Folk, _ w: Wear, _ act: Act, _ beat: Int) -> ModelID { let v = seen(p, w, act); return "folk.\(p.kind.rawValue).\(v.dress.rawValue)\(v.style)\(v.weapon.rawValue)\(v.tool.map { "\($0.rawValue)" } ?? "").\(act)\(beat)" }
    private static func seen(_ p: Folk, _ w: Wear, _ act: Act) -> Wear { var v = w; v.style = w.style % p.styles; if act != .work { v.tool = nil }; if !act.shows { v.weapon = .none }
        if act == .run, v.weapon != .none, v.weapon != .bow { v.weapon = .sword }; if act == .work { if v.tool == nil { v.tool = .hammer }; v.dress = v.dress == .child ? .child : .plain }
        if v.weapon == .none, act == .aim { v.weapon = .none }; return v }
    // Clothing and weapons do not change the length of a leg. Childhood does.
    static let steps: [BodyKind: [SIMD2<Float>]] = Dictionary(uniqueKeysWithValues: folk.map { p in
        (p.kind, [Wear(), Wear(dress: .child)].map { w in
            SIMD2(cycle(p, w, .walk).measured(), cycle(p, w, .run).measured())
        })
    })
    static func cycle(_ p: Folk, _ w: Wear, _ a: Act) -> FootCycle {
        FootCycle((0..<a.frames).map { figure(p, w, a, $0) }, running: a == .run)
    }
    /// The figures of one outfit.
    static func define(_ kind: BodyKind, look: UInt16) -> [SceneChange] {
        guard let p = byKind[kind] else { return [] }; let w = Wear.all[Int(look >> 8) % Wear.all.count]
        return Act.allCases.flatMap { a -> [SceneChange] in
            let poses = cycle(p, seen(p, w, a), a)
            return (0..<poses.count).map { .define(name(p, w, a, $0), poses.pose($0).boxes) }
        }
    }
    private static func costumes(_ p: Folk) -> [CrowdCostume] { Act.allCases.flatMap { act -> [CrowdCostume] in
        var joints: [ModelID: SIMD3<Float>] = [:]
        let frames = Wear.all.map { w -> [ModelID] in
            let stride = steps[p.kind]![w.dress == .child ? 1 : 0]
            let reach = Int(act == .run ? stride.y : act == .walk || act == .carry ? stride.x : 0) / 4
            let order = reach > 0 ? Array(0..<4 * reach) : act.order
            return order.map { b in
                let id = name(p, w, act, b), key = reach == 0 ? b : ((b + reach / 2) / reach) & 3
                joints[id] = act.lies ? SIMD3(-1, 7, 0) : Rig(p, seen(p, w, act), act, key).joints
                return id
            }
        }
        return act.postures.map { var c = CrowdCostume(kind: p.kind.rawValue, posture: $0.rawValue, frames: frames, cloth: p.cloth); c.joints = joints; c.blood = p.blood; c.fallen = $0 == .dead; c.ownLegs = true; c.shines = true; return c } } }

    // MARK: Modelling
    /// Clothes in the colour of the banner, a second dye that is fur, skin or trousers, and whatever is forged.
    static let coat = CrowdCostume.coat, second = CrowdCostume.trousers, metal: UInt32 = 0xFD00FD
    static let ink = CityCast.ink, white: UInt32 = 0xFFF8EA, cream = CityCast.cream, leather = CityCast.leather, dark: UInt32 = 0x2E2939, wood: UInt32 = 0x9A6A3F, gold = CityCast.gold, rose: UInt32 = 0xF08C96, tan: UInt32 = 0xD8B27A

    struct Clay { var legs: [Range<Int>] = []
        var boxes: [Box] = []
        /// Where the next blocks are measured from.
        var at = SIMD3<Float>.zero
        /// Above the belt everything leans forward by so much at the neck.
        var belt: Float = 0, trunk: Float = 1, lean: Float = 0
        private func shift(_ z: Float) -> Float { lean == 0 || z < belt ? 0 : (lean * min(1.4, (z - belt + 1) / trunk)).rounded() }
        mutating func put(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: VoxelEngine.Material = .matte, glow: UInt8 = 0) { guard w > 0, d > 0, h > 0 else { return }
            let l = SIMD3(x, y, z) + at, top = l.z + h; var z0 = l.z
            while z0 < top { let k = shift(z0); var z1 = z0 + 1; while z1 < top, shift(z1) == k { z1 += 1 }; z1 = min(z1, top); boxes.append(Box(low: [l.x + k, l.y, z0], high: [l.x + k + w, l.y + d, z1], color: c, material: c == FiguresPeoples.metal || c == FiguresPeoples.gold ? .metal : m, emission: glow)); z0 = z1 } }
        /// Across the middle; `d` is even.
        mutating func mid(_ x: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: VoxelEngine.Material = .matte, glow: UInt8 = 0) { put(x, -d / 2, z, w, d, h, c, m, glow: glow) }
        /// Once on each side, `y` from the middle outwards.
        mutating func pair(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, _ m: VoxelEngine.Material = .matte, glow: UInt8 = 0) { put(x, y, z, w, d, h, c, m, glow: glow); put(x, -y - d, z, w, d, h, c, m, glow: glow) }
        /// A limb from one point to another, stepping from block to block; the points are the low corners of its ends.
        mutating func limb(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: SIMD3<Float>, _ c: UInt32, _ m: VoxelEngine.Material = .matte, glow: UInt8 = 0) { let d = b - a, n = max(1, max(abs(d.x), abs(d.y), abs(d.z)).rounded(.up)); var from: SIMD3<Float>?, last = SIMD3<Float>.zero
            func p(_ i: Float) -> SIMD3<Float> { (a + d * (i / n)).rounded(.toNearestOrAwayFromZero) }
            /// Steps along one axis become one block.
            func ends(_ q: SIMD3<Float>) -> Bool { guard let f = from else { return false }; let e = q - f; return (e.x != 0 ? 1 : 0) + (e.y != 0 ? 1 : 0) + (e.z != 0 ? 1 : 0) > 1 }
            for i in 0...Int(n) { let q = p(Float(i)); if ends(q), let f = from { block(f, last, t, c, m, glow); from = q } else if from == nil { from = q }; last = q }
            if let f = from { block(f, last, t, c, m, glow) } }
        private mutating func block(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: SIMD3<Float>, _ c: UInt32, _ m: VoxelEngine.Material, _ glow: UInt8) { let l = simd_min(a, b), s = simd_max(a, b) - l + t; put(l.x, l.y, l.z, s.x, s.y, s.z, c, m, glow: glow) }
        /// Eyes on a face whose skin ends at `x`. Shut, they are a line.
        mutating func eyes(_ f: Face, _ x: Float, _ y: Float, _ z: Float, _ c: UInt32 = FiguresPeoples.ink, tall: Float = 1, glow: UInt8 = 0) { if f.shut { pair(x - 1, y, z, 1, 1, 1, FiguresPeoples.dark) } else { pair(x - 1, y, z, 1, 1, tall, c, glow: glow) } }
        /// Along the ground, head towards +x, the neck at 7. On its back, or face down.
        mutating func lay(neck: Float, onFront: Bool, back: Float) { for i in boxes.indices { let b = boxes[i]; (boxes[i].low.x, boxes[i].high.x) = (b.low.z - neck + 7, b.high.z - neck + 7)
                (boxes[i].low.z, boxes[i].high.z) = onFront ? (back - b.high.x, back - b.low.x) : (b.low.x + back, b.high.x + back) }
            // What hangs behind is flattened under the body.
            boxes = boxes.compactMap { var b = $0; if b.high.z <= 0 { b.low.z = 0; b.high.z = 1 }; b.low.z = max(0, b.low.z); return b } } }
    struct Face { var shut = false, gape = false, style = 0, isChild = false }

    // MARK: A people
    enum Foot { case boot, paw, hoof, bird, web, claw, bare }
    enum Hand { case plain, wing, flipper, pincer, claw, twig }
    enum Cut { case tunic, robe, vest, kilt, apron, poncho, tails, scarf }
    enum Under { case legs, coil, puddle, stalks, tentacles }
    struct Folk: Sendable { var kind: BodyKind, cloth: [SIMD2<UInt32>], blood: UInt32
        /// Hips above the ground, hips to neck, half the width, and front to back.
        var leg: Float = 9, trunk: Float = 8, half: Float = 3, deep: Float = 4, thick: Float = 2, arm: Float = 2, reach: Float = 7
        var foot = Foot.boot, hand = Hand.plain, cut = Cut.tunic, under = Under.legs
        var skin = second, skins: [UInt32] = [], legs: UInt32? = nil, sleeve: UInt32? = nil, belly: UInt32? = nil, trim = cream, styles = 2, stuff = VoxelEngine.Material.matte
        /// Where a crown or helmet sits, from the middle of the neck: its low corner, its length and its width.
        var cap = SIMD4<Float>(-3, 6, 6, 6), ahead: Float = 0
        var head: @Sendable (inout Clay, Face) -> Void = { _, _ in }, back: @Sendable (inout Clay, Rig) -> Void = { _, _ in }
        init(_ kind: BodyKind, _ coats: [UInt32], _ seconds: [UInt32], blood: UInt32 = 0xB3202C, _ shape: (inout Folk) -> Void) { (self.kind, self.blood) = (kind, blood); cloth = coats.flatMap { c in seconds.map { SIMD2(c, $0) } }; shape(&self) }
        func flesh(_ style: Int) -> UInt32 { skins.isEmpty ? skin : skins[style % skins.count] } }

    /// Where everything of a body is in one frame.
    struct Rig { let p: Folk, wear: Wear, act: Act, beat: Int
        var belt, trunk, half, deep: Float, lean: Float = 0, feet: (SIMD2<Float>, SIMD2<Float>) = (.zero, .zero)
        /// From the shoulder; y is outwards.
        var hands: (SIMD3<Float>, SIMD3<Float>), nod = SIMD2<Float>.zero, face = Face(), sway: Float = 0, sits = false
        var neck: Float { belt + trunk }
        var joints: SIMD3<Float> { SIMD3(belt, neck, lean.rounded()) }
        init(_ p: Folk, _ w: Wear, _ act: Act, _ beat: Int) { (self.p, wear, self.act, self.beat) = (p, w, act, beat); let isChild = w.dress == .child, leg = isChild ? max(3, (p.leg * 0.7).rounded()) : p.leg, r = isChild ? p.reach - 2 : p.reach
            belt = leg; trunk = isChild ? max(6, p.trunk - 2) : p.trunk; half = p.half; deep = p.deep; hands = ([0, 0, -r], [0, 0, -r]); face.style = w.style % p.styles; face.isChild = isChild
            let wave = ([1, 0, -1, 0] as [Float])[beat & 3], step = min(4, max(2, (leg * 0.4).rounded()))
            switch act {
            case .walk, .carry: sway = wave; belt += Float(beat & 1); feet = ([-wave * step, beat == 3 ? 2 : 0], [wave * step, beat == 1 ? 2 : 0]); hands = ([wave * 3, 0, 1 - r], [-wave * 3, 0, 1 - r]); if act == .carry { hands = ([5, -1, -4], [5, -1, -4]); lean = -1 }
            case .run: sway = wave; belt += beat & 1 == 1 ? 2 : 0; lean = 3; let s = step + 1; let f: [(SIMD2<Float>, SIMD2<Float>)] = [([-s, 2], [s, 0]), ([0, 1], [-1, 4]), ([s, 0], [-s, 2]), ([-1, 4], [0, 1])]; feet = f[beat]; hands = ([wave * 5, 0, 3 - r + abs(wave) * 2], [-wave * 5, 0, 3 - r + abs(wave) * 2])
            case .stand: if beat == 1 { hands.0 = [1, 2, -4]; nod = [0, 0] } else if beat == 2 { nod = [1, -1]; hands.1 = [4, 0, -3] }
            case .strike: lean = [-1, 2, 3][beat]; sway = [1, 0, -1][beat]; feet = ([-2, 0], [[0, 3, 3][beat], 0]); hands = ([[3, -2, -3][beat], 1, 2 - r], [[-3, 5, 6], [5, 0, 2], [5, 0, -4]][beat]); face.gape = beat > 0
                if w.weapon == .none { hands.0 = [[4, -1, 1][beat], 0, -3] }
                if w.weapon == .spear { hands.1 = [[-3, 0, -3], [6, 0, -2], [4, 0, -2]][beat]; hands.0 = [5, -2, -4] }
                if w.weapon == .bow || w.weapon == .horn { lean = beat == 2 ? -1 : 0; feet = ([-2, 0], [2, 0]); hands = ([6, -1, -1], [[3, 1, 0], [-2, 2, -1], [-3, 2, 0]][beat]); if w.weapon == .horn { hands.1 = [3, 0, -3]; hands.0 = [6, -2, -2] }; face.gape = false }
                if w.weapon == .staff { hands.1 = [[-1, 1, 3], [5, 0, 3], [5, 0, 0]][beat]; hands.0 = [[2, 2, 3], [5, 0, 1], [5, 1, 0]][beat] }
            case .aim: feet = ([-2, 0], [2, 0]); hands = ([6, -1, -1], [-2, 2, -1]); if w.weapon == .horn { hands.1 = [3, 0, -3] }; if w.weapon == .none { hands.1 = [6, 0, 0] }
            case .work: lean = [-1, 1, 3][beat]; feet = ([-1, 0], [2, 0]); let u: [(SIMD3<Float>, SIMD3<Float>)] = [([-1, 0, 4], [-1, 0, 5]), ([5, -1, 0], [5, -1, 1]), ([5, -1, -5], [5, -1, -4])]; hands = u[beat]
                switch w.tool { case .rod?: lean = [0, -1, -1][beat]; hands = ([5, -1, -3], [4, -1, -4]); case .broom?: lean = 1; hands = ([5, -1, -2], [4 - Float(beat), -1, -5]); case .hoe?: lean = 2; let v: [(SIMD3<Float>, SIMD3<Float>)] = [([5, -1, -4], [2, -1, -5]), ([7, -1, -4], [4, -1, -5]), ([4, -1, -4], [1, -1, -5])]; hands = v[beat]; default: break }
            case .sit: sits = true; belt = max(2, p.thick); feet = ([leg - 1, 0], [leg - 1, 0]); hands = ([4, 0, 2 - r], [3, 0, 1 - r]); nod = [1, 0]
            case .sleep: hands = ([3, -2, -6], [3, -2, -5]); face.shut = true
            case .dead: face.shut = true; face.gape = true; hands = beat == 0 ? ([0, 5, -1], [2, 4, -7]) : ([-1, 5, 3], [0, 4, -6]); feet = beat == 0 ? ([0, 0], [1, 1]) : ([0, 1], [-1, 0]); half = p.half
            case .down: face.gape = true; hands = beat == 0 ? ([5, 1, 1], [4, 2, -4]) : ([3, 3, 2], [6, 0, 0]); feet = beat == 0 ? ([3, 3], [0, 0]) : ([0, 0], [4, 4])
            case .crawl: hands = beat == 0 ? ([2, 0, 5], [2, 1, -3]) : ([2, 1, -3], [2, 0, 5]); feet = beat == 0 ? ([0, 0], [1, 2]) : ([1, 2], [0, 0]); face.gape = true
            case .stagger: lean = -2; feet = ([-2, 0], [2, 1]); hands = ([-2, 3, 1], [3, 2, 1]); nod = [-1, 0]; face.gape = true
            case .kneel: belt = max(2, (leg * 0.5).rounded()); feet = ([-(leg * 0.6).rounded(), 0], [1, 0]); lean = 4; hands = beat == 0 ? ([5, -1, -5], [5, -1, -6]) : ([4, -1, -2], [4, -1, -3]); nod = [1, beat == 0 ? -1 : 0]; face.gape = beat == 1
            case .climb: belt += Float(beat); feet = beat == 0 ? ([2, 3], [1, 0]) : ([1, 1], [2, 4]); hands = beat == 0 ? ([4, 0, 5], [4, 0, 0]) : ([4, 0, 0], [4, 0, 5]); nod = [0, 1] } } }

    // MARK: The figure
    static func figure(_ p: Folk, _ w: Wear, _ act: Act, _ beat: Int) -> FootPose { let r = Rig(p, w, act, beat); var s = Clay(); s.belt = r.belt; s.trunk = r.trunk; s.lean = r.lean
        let b = r.belt, n = r.neck, h = r.half, d = r.deep, back = -(d / 2).rounded(), front = back + d, flesh = p.flesh(r.face.style), isRobed = p.cut == .robe && !r.sits && !act.lies
        under(&s, r, flesh)
        // Trunk and clothes.
        let covered = p.cut == .tunic || p.cut == .robe || p.cut == .tails; s.mid(back, b, d, h * 2, n - b, covered ? coat : flesh, p.stuff); if let c = p.belly, !covered { s.mid(front - 1, b, 1, h * 2 - 2, n - b - 1, c, p.stuff) }
        p.back(&s, r)
        switch p.cut {
        case .tunic: s.mid(back, b, d, h * 2, 1, leather); s.mid(front - 1, b, 1, 2, 1, gold); if !r.sits { s.mid(back, b - 2, d, h * 2, 2, coat) }; s.mid(front - 1, n - 2, 1, 2, 2, p.trim)
        case .robe: if isRobed { let k = r.sway; s.mid(back, max(3, (b / 2).rounded()), d, h * 2, b - max(3, (b / 2).rounded()), coat); s.mid(back - 1 + min(0, k), 1, d + 2 + abs(k), h * 2, max(3, (b / 2).rounded()) - 1, coat); s.mid(back - 1 + min(0, k), 1, d + 2 + abs(k), h * 2, 1, p.trim) } else if r.sits { s.mid(back, 0, d + 5, h * 2, 3, coat); s.mid(front + 4, 0, 1, h * 2, 3, p.trim) } else { s.mid(back, 2, d, h * 2, b - 2, coat) }
            s.mid(back, b, d, h * 2, 1, p.trim); s.mid(front - 1, b + 1, 1, 2, n - b - 1, p.trim)
        case .vest: s.mid(back, b + 1, d - 1, h * 2, n - b - 1, coat); s.pair(front - 1, 1, b + 1, 1, h - 1, n - b - 1, coat); s.put(front - 1, 1, b + 3, 1, 1, 1, gold)
        case .kilt: if !r.sits { s.mid(back, b - 3, d, h * 2, 4, coat) } else { s.mid(back, b, d, h * 2, 1, coat) }; s.mid(back, b + 1, d, h * 2, 1, leather); s.limb([front - 1, -h, n - 2], [front - 1, h - 1, b + 2], [1, 1, 1], leather); s.mid(back, n - 3, 1, h * 2, 2, leather)
        case .apron: s.mid(front, max(1, b - 3), 1, h * 2 - 2, n - b, coat); s.mid(back, b + 1, d, h * 2, 1, coat); s.pair(back, 1, n - 1, d, 1, 1, coat); s.mid(front, b + 1, 1, 2, 1, p.trim)
        case .poncho: break
        case .tails: s.mid(back - 1, b - 5, 2, h * 2, 6, coat); s.mid(front - 1, b, 1, 2, n - b, white); s.mid(front - 1, n - 2, 1, 2, 1, ink); s.put(front - 1, 1, b + 2, 1, 1, 1, gold); s.put(front - 1, 1, b + 4, 1, 1, 1, gold)
        case .scarf: s.mid(back - 1, n - 2, d + 2, h * 2, 2, coat); s.put(back - 2, 0, n - 6 + r.sway, 1, 2, 5, coat); s.put(back - 2, 0, n - 6 + r.sway, 1, 2, 1, p.trim) }
        rank(&s, r)
        arms(&s, r, flesh)
        if p.cut == .poncho { let y = h * 2 + p.arm * 2; s.mid(back - 1, n - 5, d + 2, y, 4, coat); s.mid(back, n - 1, d, h * 2, 1, coat); s.mid(back - 1, n - 4, d + 2, y, 1, p.trim); s.mid(back, n - 7, d, h * 2, 2, coat) }
        s.at = [p.ahead + r.nod.x, 0, n + r.nod.y]; p.head(&s, r.face)
        headwear(&s, w, p.cap)
        s.at = .zero
        if act == .carry { load(&s, x: front + r.lean + 1, z: b + (r.trunk * 0.3).rounded(), r) }
        if act == .sleep { s.lay(neck: n, onFront: false, back: -back + 2); bedding(&s, r) }
        else if act.lies { s.lay(neck: n, onFront: act == .crawl || act == .dead && beat == 1, back: act == .crawl || act == .dead && beat == 1 ? front + 1 : -back) }
        return FootPose(boxes: s.boxes, legs: act == .walk || act == .run || act == .carry ? s.legs : []) }

    static func rank(_ s: inout Clay, _ r: Rig) {
        let b = r.belt, n = r.neck, h = r.half, d = r.deep, back = -(d / 2).rounded(), front = back + d, act = r.act
        switch r.wear.dress {
        case .armour: s.mid(back - 1, b + 2, d + 2, h * 2, n - b - 2, CrowdCostume.plate, .metal); s.mid(front + 1, max(1, b - 4), 1, 2, n - max(1, b - 4) - 2, coat); s.mid(back - 2, max(1, b - 3), 1, 4, n - max(1, b - 3) - 1, coat)
        case .crown where !act.lies && !r.sits: let k = max(0, r.sway) + max(0, r.lean); s.mid(back - 2, 4, 2, h * 2 + 2, n - 6, coat); s.mid(back - 3 - k, 1, 3, h * 2 + 4, max(1, min(6, n - 8)), coat); s.mid(back - 3 - k, 1, 3, h * 2 + 4, 1, white); s.mid(back - 2, n - 3, d + 3, h * 2 + 2, 3, white); s.pair(front, h - 1, n - 2, 1, 1, 1, ink); s.pair(back, h, n - 3, 1, 1, 1, ink); s.mid(front, n - 3, 2, 2, 2, gold)
        case .crown: s.mid(back - 1, n - 3, d + 2, h * 2 + 2, 3, white); s.mid(back - 1, b, 1, h * 2, n - b - 3, coat)
        case .leader: s.limb([front, -h, n - 2], [front, h - 1, b + 1], [1, 1, 2], gold); s.mid(back - 1, b + 1, 1, h * 2, 2, gold)
        case .child: if r.face.style == 0 { s.mid(front, n - 4, 1, 4, 3, white) }
        case .plain: break }
    }
    static func headwear(_ s: inout Clay, _ w: Wear, _ c: SIMD4<Float>) {
        switch w.dress {
        case .crown: s.mid(c.x, c.y, c.z, c.w, 1, gold); for i in 0..<Int(c.z / 2 + 0.5) { s.pair(c.x + Float(i) * 2, c.w / 2 - 1, c.y + 1, 1, 1, i & 1 == 0 ? 2 : 1, gold) }; s.mid(c.x + c.z - 1, c.y + 1, 1, 2, 2, gold); s.mid(c.x + c.z - 1, c.y, 1, 2, 1, 0xE8455A); if c.z > 2, c.w > 2 { s.mid(c.x + 1, c.y, c.z - 2, c.w - 2, 1, 0xB03A5B) }
        case .armour: helmet(&s, c, dye: CrowdCostume.helm)
        case .leader: s.mid(c.x - 1, c.y, c.z + 2, c.w + 2, 1, coat); s.mid(c.x, c.y + 1, c.z, c.w, 2, coat); s.mid(c.x, c.y + 1, c.z, c.w, 1, gold); s.put(c.x, -c.w / 2 - 1, c.y + 1, 1, 1, 5, white)
        case .child: if w.style == 1 { s.mid(c.x + 1, c.y, 3, 2, 1, coat); s.pair(c.x + 1, 1, c.y, 3, 2, 2, coat) }
        case .plain: break }
    }
    static func bedding(_ s: inout Clay, _ r: Rig) {
        let h = r.half, d = r.deep, n = r.neck
        s.put(7, -4, 0, 7, 8, 2, white); s.put(6 - n, -h - 2, 0, n - 1, h * 2 + 4, d + 2, coat); s.put(4, -h - 2, 0, 2, h * 2 + 4, d + 3, r.p.trim)
    }

    private static func under(_ s: inout Clay, _ r: Rig, _ flesh: UInt32) { let p = r.p, b = r.belt, t = p.thick, h = r.half, d = r.deep, back = -(d / 2).rounded(), c = p.legs ?? flesh, w = r.sway
        switch p.under {
        case .coil: s.mid(back, 3, d, h * 2, b - 3, flesh, p.stuff); s.mid(-5 + w, 0, 10, h * 2 + 4, 3, flesh); s.mid(-3 + w, 1, 6, h * 2, 2, 0xE9D9A0); s.mid(-3, 2, 6, h * 2 + 2, 2, flesh); s.limb([-5 + w, 2, 0], [-10 + w, -3 - w, 0], [3, 3, 2], flesh); s.put(-12 + w, -4 - w, 0, 2, 2, 1, flesh)
        case .puddle: s.mid(back, 1, d, h * 2, b - 1, flesh, p.stuff); s.mid(-4 - abs(w), 0, 8 + abs(w) * 2, h * 2 + 2, 3, flesh, p.stuff); s.mid(-5 + w, 0, 10, h * 2 + 4, 1, flesh, p.stuff)
        case .tentacles: for (i, y) in ([-4, -2, 0, 2] as [Float]).enumerated() { let start = s.boxes.count; defer { s.legs.append(start..<s.boxes.count) }; let k = i & 1 == 0 ? w : -w; s.limb([-1, y, b], [k * 2 + (i & 1 == 0 ? 2 : -3), y, 0], [2, 2, 2], flesh); s.put(k * 2 + (i & 1 == 0 ? 3 : -4), y, 0, 2, 2, 1, flesh) }
        case .stalks: for (i, f) in [r.feet.0, r.feet.1].enumerated() { for x in [-3, 2] as [Float] { let start = s.boxes.count; defer { s.legs.append(start..<s.boxes.count) }; let y: Float = i == 0 ? -h - 2 : h, k = (i == 0) == (x < 0) ? f.x : -f.x; s.limb([x, i == 0 ? -h : h - 2, b], [x, y, (b / 2).rounded()], [2, 2, 2], c, p.stuff); s.limb([x, y, (b / 2).rounded()], [x + k / 2, i == 0 ? y - 1 : y + 1, 0], [1, 2, 1], c, p.stuff) } }
        case .legs: let y = h >= 4 || t > 2 ? h - t : 1
            for (i, f) in [r.feet.0, r.feet.1].enumerated() { let start = s.boxes.count; defer { s.legs.append(start..<s.boxes.count) }; let q = i == 0 ? -y - t : y, end = f.y
                if t == 2, !r.sits, b - end >= 3, p.foot == .boot || p.foot == .bare {
                    CityCast.step(&s.boxes, y: q, waist: b, swing: f.x, lift: end, pants: c, shoe: p.foot == .boot ? dark : flesh, material: p.stuff)
                    continue
                }
                if r.sits { s.put(back, q, 0, f.x - back, t, t, c, p.stuff) } else { let bird = p.foot == .bird; if bird { s.limb([-1, q, b - 2], [-1, q, b], [t, t, 1], c); s.limb([0, q + (t / 2).rounded(.down), b - 3], [f.x, q + (t / 2).rounded(.down), end], [1, 1, 1], 0xE9A13B) } else { s.limb([-(t / 2).rounded(), q, b], [f.x - (t / 2).rounded(), q, end], [t, t, 1], c, p.stuff) } }
                let x = r.sits ? f.x : f.x - (t / 2).rounded(), up: Float = r.sits ? 1 : 0
                switch p.foot {
                case .boot: s.put(x, q, end, t + 1, t, 1 + up * 2, dark); s.put(x, q, end + 1, t, t, up > 0 ? 2 : 1, dark)
                case .paw: s.put(x, q, end, t + 1, t, 1 + up * 2, c)
                case .bare: s.put(x, q, end, t + 1, t, 1 + up * 2, flesh)
                case .hoof: s.put(x, q, end, t, t, 2 + up, ink)
                case .bird: s.put(f.x - 1, q, end, 4, t, 1, 0xE9A13B)
                case .web: s.put(x, i == 0 ? q - 1 : q, end, t + 2, t + 1, 1 + up * 3, p.trim)
                case .claw: s.put(x, q, end, t + 1, t, 1 + up, c); s.put(x + t + 1, q, end, 1, 1, 1, white); if t > 1 { s.put(x + t + 1, q + t - 1, end, 1, 1, 1, white) } } } } }

    private static func arms(_ s: inout Clay, _ r: Rig, _ flesh: UInt32) { let p = r.p, t = p.arm, h = r.half, top = r.neck - t, w = r.wear, x = -(t / 2).rounded()
        let sleeve = p.sleeve ?? (p.cut == .tunic || p.cut == .robe || p.cut == .tails ? coat : flesh); var grip = SIMD3<Float>.zero, other = SIMD3<Float>.zero
        for (i, to) in [r.hands.0, r.hands.1].enumerated() { let side: Float = i == 0 ? -1 : 1
            func out(_ y: Float) -> Float { side > 0 ? h + y : -h - t - y }
            let a = SIMD3(x, out(0), top), end = SIMD3(x + to.x, out(to.y), top + to.z), bend = (a + end) / 2 + (abs(to.z) + abs(to.x) < p.reach - 1 ? SIMD3(-1, side, -2) : .zero), th = SIMD3<Float>(t, t, t)
            // A hand in the middle of the body reaches there in front of it.
            s.limb(a, bend.rounded(.toNearestOrAwayFromZero), th, sleeve, p.stuff)
            switch p.hand {
            case .wing: s.limb(bend.rounded(.toNearestOrAwayFromZero), end, th, flesh); s.put(end.x - 3, end.y, end.z - 1, 3, t, 3, flesh); s.put(bend.x.rounded() - 3, end.y, min(end.z, bend.z.rounded()) - 1, 3, t, max(2, abs(bend.z.rounded() - end.z)) + 2, flesh); s.put(end.x - 2, end.y, end.z - 2, 3, t, 1, dark)
            case .flipper: s.limb(bend.rounded(.toNearestOrAwayFromZero), end, [t + 1, t, t], flesh); s.put(end.x, end.y, end.z - 1, t + 1, t, 1, flesh)
            case .pincer: s.limb(bend.rounded(.toNearestOrAwayFromZero), end, th, flesh, p.stuff); let g = i == 1 ? Float(1) : 0; s.put(end.x, end.y - 1, end.z, 3 + g, t + 2, 3, flesh, p.stuff); s.put(end.x + 3 + g, end.y - 1, end.z + 2, 2 + g, t + 2, 2, flesh, p.stuff); s.put(end.x + 3 + g, end.y - 1, end.z - 1, 2, t + 2, 2, flesh, p.stuff); s.put(end.x + 5 + g, end.y, end.z + 1, 1, t, 1, white)
            case .claw: s.limb(bend.rounded(.toNearestOrAwayFromZero), end, th, flesh); s.put(end.x + t, end.y, end.z - 1, 1, 1, 1, white); s.put(end.x + t, end.y + t - 1, end.z - 1, 1, 1, 1, white)
            case .twig: s.limb(bend.rounded(.toNearestOrAwayFromZero), end, th, flesh); s.put(end.x + 1, end.y, end.z - 2, 1, 1, 2, flesh); s.put(end.x - 1, end.y + t - 1, end.z - 1, 1, 1, 1, flesh)
            case .plain: s.limb(bend.rounded(.toNearestOrAwayFromZero), end, th, flesh, p.stuff) }
            if w.dress == .armour { s.put(a.x - 1, side > 0 ? a.y : a.y - 1, top, t + 2, t + 1, t + 1, CrowdCostume.plate, .metal); if to.z < 0 { s.put(end.x - 0, end.y, end.z + 1, t, t, 2, CrowdCostume.plate, .metal) } }
            if i == 1 { grip = end } else { other = end } }
        if r.act == .work { if w.dress == .child { return }; hold(&s, tool: w.tool ?? .hammer, grip, r.beat) } else if r.act.shows, w.weapon != .none { hold(&s, w.weapon, grip, other, r) }
        else if r.act == .stand, r.beat == 1, w.dress == .child { s.limb([grip.x + 1, grip.y, grip.z], [grip.x + 1, grip.y, r.neck + 13], [1, 1, 1], white); s.put(grip.x - 1, grip.y - 2, r.neck + 14, 5, 5, 6, coat); s.put(grip.x, grip.y - 1, r.neck + 20, 3, 3, 1, coat); s.put(grip.x + 3, grip.y + 2, r.neck + 17, 1, 1, 2, white) } }

    // MARK: Things in hand
    static func helmet(_ s: inout Clay, _ c: SIMD4<Float>, dye: UInt32 = metal) {
        s.mid(c.x - 1, c.y - 2, c.z + 1, c.w + 2, 2, dye, .metal); s.mid(c.x, c.y, c.z, c.w, 1, dye, .metal); s.mid(c.x + 1, c.y + 1, max(1, c.z - 2), 2, 1, dye, .metal); s.mid(c.x - 1, c.y + 2, c.z, 2, 2, coat); s.mid(c.x - 3, c.y, 2, 2, 3, coat) }
    static func hold(_ s: inout Clay, _ weapon: Weapon, _ g: SIMD3<Float>, _ other: SIMD3<Float>, _ r: Rig, quiver: Bool = true) { let strikes = r.act == .strike, beat = r.beat, l = s.lean; s.lean = 0; defer { s.lean = l }
        let bent = l == 0 || g.z < s.belt ? 0 : (l * min(1.4, (g.z - s.belt + 1) / s.trunk)).rounded(), y = g.y + (r.p.arm / 2).rounded(.down), at = SIMD3(g.x + 1 + bent, y, g.z)
        /// Which way it points: up at rest, back, down and through in a blow.
        let way: SIMD2<Float> = strikes ? [[-0.6, 0.8], [0.8, 0.6], [1, -0.35]][beat] : r.act == .run ? [0.5, 0.85] : [0.25, 0.97]
        func p(_ k: Float, _ off: Float = 0) -> SIMD3<Float> { (at + SIMD3(way.x * k - way.y * off, 0, way.y * k + way.x * off)).rounded(.toNearestOrAwayFromZero) }
        switch weapon {
        case .none: break
        case .sword: s.limb(p(-1), p(1), [1, 1, 1], leather); s.limb(p(2, -2), p(2, 2), [1, 1, 1], gold); s.limb(p(3), p(11), [1, 1, 1], metal); s.limb(p(3, 1), p(9, 1), [1, 1, 1], metal)
        case .axe: s.limb(p(-3), p(10), [1, 1, 1], wood); for k in 6...10 { let f = Float(k); s.limb(p(f, 1), p(f, k == 8 ? 4 : 5).with(z: p(f, k == 8 ? 4 : 5).z), [1, 1, 1], metal) }; s.limb(p(8, -1), p(8, -2), [1, 1, 1], metal)
        case .hammer: s.limb(p(-3), p(9), [1, 1, 1], wood); for f in [8, 9, 10, 11] as [Float] { let a = p(f, -3), b = p(f, 3); s.limb([a.x, a.y - 1, a.z], [b.x, b.y - 1, b.z], [1, 3, 1], metal) }
        case .spear: let along: SIMD2<Float> = strikes ? [1, 0.1] : [0.12, 1]; func q(_ k: Float) -> SIMD3<Float> { (at + SIMD3(along.x * k, 0, along.y * k)).rounded(.toNearestOrAwayFromZero) }
            let low: Float = strikes ? -8 : -min(7, at.z); s.limb(q(low), q(11), [1, 1, 1], wood); s.limb(q(12), q(17), [1, 1, 1], metal); let a = q(12), b = q(14); if strikes { s.put(a.x, a.y, a.z - 1, 3, 1, 3, metal) } else { s.put(a.x - 1, a.y, a.z, 3, 1, 3, metal) }; s.put(b.x, b.y, b.z, 1, 1, 1, metal); let c = q(10); s.put(c.x, c.y - 1, c.z - (strikes ? 3 : 2), 1, 1, 3, coat)
        case .bow: let ready = strikes || r.act == .aim, bx = other.x + 2 + (ready ? bent : 0), by = other.y, bz = other.z + 1, k: Float = ready ? 1 : 0.8
            s.limb([bx, by, bz - 2], [bx, by, bz + 2], [1, 1, 1], leather); for u in [1, -1] as [Float] { s.limb([bx, by, bz + 3 * u], [bx - 1, by, bz + 5 * u * k], [1, 1, 1], metal); s.limb([bx - 1, by, bz + 5 * u], [bx - 3, by, bz + 8 * u * k], [1, 1, 1], metal) }
            let drawn: Float = strikes && beat == 1 || r.act == .aim ? 7 : 3; for u in [1, -1] as [Float] { s.limb([bx - 3, by, bz + 7 * u * k], [bx - drawn, by, bz], [1, 1, 1], white) }; if ready, !(strikes && beat == 2) { s.limb([bx - drawn, by, bz], [bx + 3, by, bz], [1, 1, 1], wood); s.put(bx + 4, by, bz, 2, 1, 1, metal) }
            if quiver { s.put(-4, -1, s.belt + 2, 2, 2, 7, leather); s.put(-4, -1, s.belt + 9, 1, 1, 2, white); s.put(-3, 0, s.belt + 9, 1, 1, 2, coat) }
        case .staff: let tall = strikes ? way : [0.05, 1]; func q(_ k: Float) -> SIMD3<Float> { (at + SIMD3(tall.x * k, 0, tall.y * k)).rounded(.toNearestOrAwayFromZero) }
            s.limb(q(strikes ? -5 : -min(8, at.z)), q(11), [1, 1, 1], wood); let o = q(13); s.put(o.x - 2, o.y - 1, o.z - 1, 1, 3, 3, metal); s.put(o.x + 2, o.y - 1, o.z - 1, 1, 3, 3, metal); s.put(o.x - 1, o.y - 1, o.z - 1, 3, 3, 3, 0xFFE28A, .glass, glow: 220); s.put(o.x, o.y, o.z + 2, 1, 1, 1, 0xFFF6CF, .glass, glow: 220)
            if strikes, beat > 0 { s.put(o.x + 3, o.y - 1, o.z + 2, 1, 1, 1, 0xFFF6CF, glow: 220); s.put(o.x + 5, o.y + 1, o.z - 1, 1, 1, 1, 0xFFE28A, glow: 220); s.put(o.x + 4, o.y, o.z - 3, 1, 1, 1, 0xFFF6CF, glow: 220) }
        case .horn: let m = strikes || r.act == .aim ? at : SIMD3(at.x + 1, at.y - 1, at.z + 2); s.limb([m.x - 4, m.y, m.z], [m.x + 1, m.y, m.z], [1, 2, 2], wood); s.limb([m.x + 2, m.y, m.z], [m.x + 7, m.y, m.z], [1, 2, 2], metal); s.put(m.x + 8, m.y - 1, m.z - 1, 2, 4, 4, metal); s.put(m.x + 10, m.y - 2, m.z - 2, 1, 6, 6, metal); if strikes, beat == 1 { s.put(m.x + 11, m.y - 1, m.z - 1, 3, 4, 4, 0xFFE28A, glow: 220); s.put(m.x + 14, m.y, m.z, 3, 2, 2, white, glow: 220) } } }

    static func hold(_ s: inout Clay, tool: Tool, _ g: SIMD3<Float>, _ beat: Int) { let l = s.lean; let bent = l == 0 || g.z < s.belt ? 0 : (l * min(1.4, (g.z - s.belt + 1) / s.trunk)).rounded(); s.lean = 0; defer { s.lean = l }
        let at = SIMD3(g.x + 1 + bent, g.y - 1, g.z), way: SIMD2<Float> = [[-0.4, 0.9], [0.7, 0.7], [1, -0.2]][beat]; func p(_ k: Float, _ off: Float = 0) -> SIMD3<Float> { (at + SIMD3(way.x * k + way.y * off, 0, way.y * k - way.x * off)).rounded(.toNearestOrAwayFromZero) }
        let steel: UInt32 = 0xAEB8C4
        switch tool {
        case .pick: s.limb(p(-3), p(9), [1, 1, 1], wood); s.limb(p(9, -1), p(9, 1), [2, 1, 2], steel); s.limb(p(9, 2), p(7, 5), [1, 1, 1], steel); s.limb(p(9, -2), p(7, -5), [1, 1, 1], steel); if beat == 2 { s.put(at.x + 9, at.y - 1, 2, 1, 1, 1, 0xB7A9A0); s.put(at.x + 11, at.y + 2, 4, 1, 1, 1, 0xD8CDBF) }
        case .axe: s.limb(p(-3), p(9), [1, 1, 1], wood); for f in [6, 7, 8, 9] as [Float] { s.limb(p(f, 1), p(f, 3), [1, 1, 1], steel) }; if beat == 2 { s.put(at.x + 10, at.y, 6, 1, 2, 1, tan); s.put(at.x + 12, at.y + 2, 8, 1, 1, 1, tan) }
        case .hammer: s.limb(p(-1), p(6), [1, 1, 1], wood); for f in [6, 7, 8] as [Float] { s.limb(p(f, -2), p(f, 2), [1, 2, 1], steel) }; if beat == 2 { s.put(at.x + 8, at.y - 1, at.z + 3, 1, 1, 1, gold, glow: 200); s.put(at.x + 10, at.y + 2, at.z + 1, 1, 1, 1, gold, glow: 200) }
        case .hoe: let e = SIMD3(at.x + 6 - Float(beat == 2 ? 3 : 0) + Float(beat == 1 ? 1 : 0), at.y, 0); s.limb([at.x - 3, at.y, at.z + 4], [e.x, e.y, 1], [1, 1, 1], wood); s.put(e.x - 2, e.y - 1, 0, 3, 3, 1, steel); if beat == 2 { s.put(e.x + 1, e.y - 2, 0, 3, 5, 1, 0x8C5A3C); s.put(e.x + 2, e.y, 1, 1, 1, 2, 0x7CB85A) }
        case .rod: let up: Float = [6, 9, 7][beat]; s.limb([at.x - 2, at.y, at.z - 1], [at.x + 13, at.y, at.z + up], [1, 1, 1], wood); s.limb([at.x + 14, at.y, at.z + up], [at.x + 14, at.y, beat == 0 ? 2 : 5], [1, 1, 1], white); if beat == 0 { s.put(at.x + 13, at.y - 1, 0, 3, 3, 2, 0xE8505A); s.put(at.x + 13, at.y - 1, 2, 3, 3, 1, white) } else { s.put(at.x + 13, at.y, 2, 2, 1, 4, 0x7FB6D8); s.put(at.x + 13, at.y, 1, 3, 1, 1, 0xF08C5A) }
        case .broom: let x = at.x + [4, 6, 2][beat]; s.limb([at.x - 2, at.y, at.z + 7], [x, at.y, 3], [1, 1, 1], wood); s.put(x - 1, at.y - 1, 2, 3, 3, 2, 0xE8505A); s.put(x - 2, at.y - 2, 0, 5, 5, 2, 0xE7C46A); if beat == 1 { s.put(x + 4, at.y, 1, 1, 1, 1, tan); s.put(x + 5, at.y - 2, 2, 1, 1, 1, tan) } } }

    /// A crate with something good in it, a sack, or a jug: whatever this people hauls.
    static func load(_ s: inout Clay, x: Float, z: Float, _ r: Rig) { switch Int(r.p.kind.rawValue) % 3 {
        case 0: s.mid(x, z, 6, 8, 6, 0xB9854E, .wood); s.mid(x + 5, z + 1, 1, 8, 1, 0x8A5C36); s.mid(x + 5, z + 4, 1, 8, 1, 0x8A5C36); s.mid(x, z + 4, 6, 8, 1, 0x8A5C36); s.mid(x + 1, z + 6, 4, 4, 1, 0xE8505A); s.pair(x + 1, 2, z + 6, 3, 1, 2, 0x86BE55); s.put(x + 3, -3, z + 6, 2, 2, 1, gold)
        case 1: s.mid(x, z, 6, 8, 6, 0xDDBF8C); s.mid(x + 1, z + 6, 4, 6, 1, 0xDDBF8C); s.mid(x + 2, z + 7, 2, 2, 1, leather); s.mid(x + 1, z + 8, 4, 4, 1, 0xDDBF8C); s.mid(x + 5, z + 2, 1, 4, 2, 0xB98F5E)
        default: s.mid(x, z, 6, 6, 6, 0xC8693F); s.mid(x + 1, z + 6, 4, 4, 1, 0xC8693F); s.mid(x, z + 3, 6, 6, 1, cream); s.mid(x + 1, z + 7, 4, 4, 1, cream); s.mid(x + 2, z + 7, 2, 2, 2, 0x8CC7E0) } }
}
extension SIMD3<Float> { fileprivate func with(z: Float) -> Self { SIMD3(x, y, z) } }

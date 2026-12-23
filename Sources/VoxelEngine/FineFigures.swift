import simd

/// The same figures at twice the grain, for the closest zooms. A figure is never drawn anew: its boxes are cut into cells of half a texel, and each part is worked over where it is,
/// so pose, proportions and outline stay those of the coarse one. Works on figures that face +x with their left side towards -y, or lie along +x.
public enum FineFigure {
    /// Cells per texel.
    public static let grain = 2
    /// Keys of `CrowdCostume.cloth` may be darker or lighter here: bits 12-15 of the key say by how much, 0 as dyed, 1-7 darker, 9-15 lighter.
    static func shaded(_ key: UInt32, _ step: Int) -> UInt32 { key == CrowdCostume.coat || key == CrowdCostume.trousers ? key | UInt32(step < 0 ? -step : step > 0 ? 8 + step : 0) << 12 : step < 0 ? mix(key, 0x140F1C, Float(-step) / 9) : mix(key, 0xFFF6E6, Float(step) / 11) }
    static func mix(_ a: UInt32, _ b: UInt32, _ t: Float) -> UInt32 { var o: UInt32 = 0; for s: UInt32 in [0, 8, 16] { let x = Float(a >> s & 255), y = Float(b >> s & 255); o |= UInt32(x + (y - x) * t) << s }; return o }

    enum Sort { case civilian, soldier, sick }
    static let ink: UInt32 = 0x1C1720, white: UInt32 = 0xF6F1E4, lip: UInt32 = 0xA8443F, teeth: UInt32 = 0xF1E7BE, steel: UInt32 = 0x8D9EB3
    private static let skins: Set<UInt32> = [0xFFCE9B, 0xCB825A, 0xF6B682, 0x96553D, 0xBDF55A], soles: Set<UInt32> = [0x2E2939, 0x211E30, 0x79432E]

    /// A solid in cells. 0 is air; otherwise colour, material << 24, glow << 32 and a bit that says there is something.
    struct Clay { static let side = 112, tall = 72, middle = 56; var cells = [UInt64](repeating: 0, count: side * side * tall)
        static func pack(_ c: UInt32, _ m: Material = .matte, _ glow: UInt8 = 0) -> UInt64 { UInt64(c & 0xFFFFFF) | UInt64(m.rawValue) << 24 | UInt64(glow) << 32 | 1 << 40 }
        @inline(__always) static func at(_ x: Int, _ y: Int, _ z: Int) -> Int? { let a = x + middle, b = y + middle; return a >= 0 && a < side && b >= 0 && b < side && z >= 0 && z < tall ? (z * side + b) * side + a : nil }
        subscript(_ p: SIMD3<Int>) -> UInt64 { get { Self.at(p.x, p.y, p.z).map { cells[$0] } ?? 0 } set { if let i = Self.at(p.x, p.y, p.z) { cells[i] = newValue } } }
        /// Rounds to whole cells. Boxes on whole texels, which is what the coarse figures are, come out exactly as they are drawn there.
        init(_ boxes: [Box], grain: Int = FineFigure.grain) { for b in boxes { var lo = SIMD3<Int>.zero, hi = lo; for k in 0..<3 { let a = (b.low[k] * Float(grain)).rounded(); lo[k] = Int(a); hi[k] = Int(max((b.high[k] * Float(grain)).rounded(), a + 1)) }
            let v = Self.pack(b.color, b.material, b.emission); for z in lo.z..<hi.z { for y in lo.y..<hi.y { for x in lo.x..<hi.x { self[SIMD3(x, y, z)] = v } } } } }
        /// Few boxes for the same cells: runs along x, joined along y, then z.
        func boxes() -> [Box] { var left = cells, out: [Box] = []; let s = Self.side; for z in 0..<Self.tall { for y in 0..<s { var x = 0; while x < s { let i = (z * s + y) * s + x, v = left[i]; guard v != 0 else { x += 1; continue }
            var w = 1; while x + w < s, left[i + w] == v { w += 1 }; var d = 1; while y + d < s, (0..<w).allSatisfy({ left[i + d * s + $0] == v }) { d += 1 }
            var h = 1; while z + h < Self.tall, (0..<d).allSatisfy({ r in (0..<w).allSatisfy { left[i + (h * s + r) * s + $0] == v } }) { h += 1 }
            for a in 0..<h { for b in 0..<d { for c in 0..<w { left[i + (a * s + b) * s + c] = 0 } } }
            let low = SIMD3(Float(x - Self.middle), Float(y - Self.middle), Float(z)); out.append(.init(low: low, high: low + SIMD3(Float(w), Float(d), Float(h)), color: UInt32(v & 0xFFFFFF), material: Material(rawValue: UInt8(v >> 24 & 255))!, emission: UInt8(v >> 32 & 255))); x += w } } }
            return out }
    }

    /// A place on the figure with its own directions: `u` to the figure's right, `v` towards its crown, `w` out of its front. All in cells from a corner.
    struct Spot { var o: SIMD3<Int>, u = SIMD3(0, 1, 0), v = SIMD3(0, 0, 1), w = SIMD3(1, 0, 0)
        func callAsFunction(_ a: Int, _ b: Int, _ c: Int) -> SIMD3<Int> { o &+ u &* a &+ v &* b &+ w &* c } }

    struct Sculptor { var clay: Clay
        /// Colours what is there. `on`: only cells of this material.
        mutating func tint(_ s: Spot, _ u: ClosedRange<Int>, _ v: ClosedRange<Int>, _ w: ClosedRange<Int>, _ c: UInt32, _ m: Material = .matte, glow: UInt8 = 0, on: Material? = nil) { for a in u { for b in v { for d in w { let p = s(a, b, d), was = clay[p]; if was != 0, on == nil || UInt8(was >> 24 & 255) == on!.rawValue { clay[p] = Clay.pack(c, m, glow) } } } } }
        mutating func put(_ s: Spot, _ u: ClosedRange<Int>, _ v: ClosedRange<Int>, _ w: ClosedRange<Int>, _ c: UInt32, _ m: Material = .matte, glow: UInt8 = 0) { for a in u { for b in v { for d in w { clay[s(a, b, d)] = Clay.pack(c, m, glow) } } } }
        mutating func cut(_ s: Spot, _ u: ClosedRange<Int>, _ v: ClosedRange<Int>, _ w: ClosedRange<Int>, on: Material? = nil) { for a in u { for b in v { for d in w { let p = s(a, b, d); if on == nil || UInt8(clay[p] >> 24 & 255) == on!.rawValue { clay[p] = 0 } } } } }
        /// Paints the outermost cell seen from the front (or, with `w` running down, from the back) within a depth. What stands before or behind stays clean.
        mutating func draw(_ s: Spot, _ u: ClosedRange<Int>, _ v: ClosedRange<Int>, from w0: Int, to w1: Int, _ c: UInt32, only: UInt32? = nil, _ m: Material = .matte, glow: UInt8 = 0) { let step = w1 >= w0 ? 1 : -1
            for a in u { for b in v { for d in stride(from: w0, through: w1, by: step) { let p = s(a, b, d), was = clay[p]; guard was != 0 else { continue }; if only == nil || UInt32(was & 0xFFFFFF) == only! { clay[p] = Clay.pack(c, m, glow) }; break } } } }
    }

    static func size(_ b: Box) -> SIMD3<Int> { let d = (b.high - b.low).rounded(.toNearestOrAwayFromZero); return SIMD3<Int>(Int(d.x), Int(d.y), Int(d.z)) }
    static func corner(_ b: Box) -> SIMD3<Int> { let p = (b.low * Float(grain)).rounded(.toNearestOrAwayFromZero); return SIMD3(Int(p.x), Int(p.y), Int(p.z)) }

    /// What the finer figure is made from: the coarse one as it is drawn, and where it bends. Made only when somebody looks closely.
    /// `wreck`: what was done to the figure, at any scale; the coarse boxes are those before it.
    public struct Recipe: Sendable, Equatable { public typealias Wreck = @Sendable (_ boxes: [Box], _ scale: Float) -> [Box]
        public var coarse: [Box], joints: SIMD3<Float>, seed: Int, wreck: Wreck?
        /// The coarse figure is drawn on whole texels, whatever its boxes say; the finer one starts from what is seen.
        public init(coarse: [Box], joints: SIMD3<Float>, seed: Int, wreck: Wreck? = nil) { (self.coarse, self.joints, self.seed, self.wreck) = (Self.drawn(coarse), joints, seed, wreck) }
        private static func drawn(_ b: [Box]) -> [Box] { b.map { var b = $0; for k in 0..<3 { let a = b.low[k].rounded(); b.high[k] = max(b.high[k].rounded(), a + 1); b.low[k] = a }; return b } }
        /// Two wrecks cannot be compared, but no two share a model's name, and recipes are kept by it.
        public static func == (a: Recipe, b: Recipe) -> Bool { a.seed == b.seed && a.joints == b.joints && (a.wreck == nil) == (b.wreck == nil) && a.coarse == b.coarse }
        public func boxes() -> [Box] { let whole = joints.x < 0 ? FineFigure.lying(coarse, seed: seed) : FineFigure.upright(coarse, joints: joints, seed: seed); guard let wreck else { return whole }
            let twice = coarse.map { var b = $0; b.low *= Float(grain); b.high *= Float(grain); return b }
            // A crawler or feeder is made hurt: nothing was done to it afterwards, and its boxes stand on half texels.
            return FineFigure.wounded(whole, plain: coarse, Self.drawn(wreck(coarse, 1)) == coarse ? twice : wreck(twice, Float(grain)), seed: seed) } }

    private static let wounds: Set<UInt32> = [Mangle.flesh, Mangle.deep, Mangle.gut, Mangle.gutDark, Mangle.bone, Mangle.oldBone]
    /// Puts the wounds of a wrecked figure on the finer one. Where the wreck left the plain figure alone the finer one shows, dried blood stains it, and everything else is the wreck's.
    static func wounded(_ whole: [Box], plain: [Box], _ wreck: [Box], seed: Int) -> [Box] {
        let fine = Clay(whole, grain: 1), before = Clay(plain), after = Clay(wreck, grain: 1); var out = after; let n = out.cells.count; var hurt = [Bool](repeating: false, count: n)
        func colour(_ v: UInt64) -> UInt32 { UInt32(v & 0xFFFFFF) }
        for i in 0..<n { if after.cells[i] == before.cells[i] { out.cells[i] = fine.cells[i] }
            else if after.cells[i] != 0, colour(after.cells[i]) == Mangle.dried { let f = fine.cells[i], c = colour(f), dyed = c & 0xFF0FFF; out.cells[i] = f == 0 ? 0 : c == teeth || c == ink || f >> 32 & 255 >= 60 ? f : Clay.pack(dyed == CrowdCostume.coat || dyed == CrowdCostume.trousers ? 0x5A151A : skins.contains(c) ? Mangle.dried : mix(c, Mangle.dried, 0.88)) }
            else { hurt[i] = true } }
        let near = [1, -1, Clay.side, -Clay.side, Clay.side * Clay.side, -Clay.side * Clay.side]
        // Fine work next to a wound would hang in the air or fall to crumbs: there the wreck's own shape stands.
        for i in 3 * Clay.side * Clay.side..<(n - 3 * Clay.side * Clay.side) where !hurt[i] && (fine.cells[i] == 0) != (before.cells[i] == 0) { if near.contains(where: { hurt[i + $0] || hurt[i + 2 * $0] || hurt[i + 3 * $0] }) { out.cells[i] = after.cells[i] } }
        let worked = out.cells, layer = Clay.side * Clay.side
        /// Where guts come out, at their upper end. Without a dark opening there they pass for a tongue or a scarf.
        func opens(_ i: Int) -> Bool { let z = i / layer; guard z >= 2, z < Clay.tall - 7 else { return false }
            return near.contains { step in (1...2).contains { let g = i + step * $0, c = colour(worked[g]); guard hurt[g], c == Mangle.gut || c == Mangle.gutDark else { return false }; let above = colour(worked[g + 4 * layer]); return above != Mangle.gut && above != Mangle.gutDark } } }
        for i in Clay.side * Clay.side..<(n - Clay.side * Clay.side) where worked[i] != 0 { let x = i % Clay.side, y = i / Clay.side % Clay.side, z = i / (Clay.side * Clay.side), c = colour(worked[i])
            if !wounds.contains(c), c != teeth, c != ink, opens(i) { out.cells[i] = Clay.pack(Mangle.deep); continue }
            if !hurt[i], !wounds.contains(c) { // Whole cloth or skin beside a wound: its edge is torn, in pieces with whole ones between.
                guard near.contains(where: { hurt[i + $0] && colour(worked[i + $0]) != Mangle.bone }), ((x + y + z + seed) >> 1) & 3 != 0 else { continue }; out.cells[i] = Clay.pack(Mangle.deep); continue }
            switch c {
            case Mangle.oldBone: if ((x >> 1) + 2 * (y >> 1) + (z >> 1)) % 5 == 0 { out.cells[i] = Clay.pack(mix(c, 0x6B5A3C, 0.4)) } // gnawed
            case Mangle.bone: if colour(worked[i - Clay.side * Clay.side]) != Mangle.bone && colour(worked[i + Clay.side * Clay.side]) == Mangle.bone { out.cells[i] = Clay.pack(Mangle.oldBone) } // lit from above, so a rib is round
            case Mangle.flesh: if ((y >> 1) + (z >> 3)) & 1 == 0 { out.cells[i] = Clay.pack(0x860E18) } // strands of muscle
            case Mangle.gut, Mangle.gutDark: if (x + y + z) % 6 < 2 { out.cells[i] = Clay.pack(mix(c, Mangle.deep, 0.35)) } // folds
            default: break } }
        return out.boxes() }

    /// One figure that stands, walks or runs. `joints`: belt, neck, lean of the chest in texels. The result is in cells: twice as large as the coarse figure.
    public static func upright(_ boxes: [Box], joints: SIMD3<Float>, seed: Int) -> [Box] {
        var s = Sculptor(clay: Clay(boxes)); let belt = Int(joints.x.rounded()) * grain
        guard let h = boxes.first(where: { skins.contains($0.color) && size($0).y == 6 && size($0).x >= 5 && size($0).z >= 5 }) else {
            if boxes.contains(where: { $0.color == 0x132334 }) { suited(&s, boxes) } else if boxes.contains(where: { $0.color == 0xED973F }) { dog(&s, boxes) }; return s.clay.boxes() }
        let skin = h.color, sick = skin == 0xBDF55A, soldier = boxes.contains { $0.color == 0xF4F7FB && size($0).x == 7 }, sort: Sort = sick ? .sick : soldier ? .soldier : .civilian
        let head = Spot(o: corner(h)), depth = size(h).x * grain, high = size(h).z * grain
        let hair = boxes.last { size($0).x == 2 && size($0).y == 6 && corner($0).z >= corner(h).z && corner($0).x <= corner(h).x }?.color ?? 0x42303B
        legs(&s, boxes, belt: belt, sort, seed)
        torso(&s, boxes, belt: belt, neck: corner(h).z, sort, seed)
        hands(&s, boxes, belt: belt, skin: skin, sort, front: corner(h).x)
        switch sort { case .civilian: person(&s, head, depth, skin: skin, hair: hair, seed)
        case .soldier: helmeted(&s, head, depth, skin: skin)
        case .sick: rotten(&s, head, depth, high, skin: skin, hair: hair, seed) }
        if soldier { rifle(&s, boxes) }
        // A paper cup: a white rim round the coffee, a brown sleeve.
        for b in boxes where b.color == 0xFFF0D1 && size(b) == SIMD3(2, 2, 2) { let o = Spot(o: corner(b)); for u in [0, 3] { for w in [0, 3] { s.cut(o, u...u, 0...3, w...w) } }; s.tint(o, 0...3, 1...2, 0...3, 0xA8713F); s.tint(o, 0...3, 3...3, 0...3, white); s.tint(o, 1...2, 3...3, 1...2, 0x4A2A1A) }
        // A telephone, held up to read: lit towards its owner, a light rim, the lens on its back.
        for b in boxes where b.color == 0x2F3446 && size(b) == SIMD3(1, 2, 3) { let o = Spot(o: corner(b)); s.tint(o, 0...3, 0...5, 0...0, 0x9FD8F5); s.tint(o, 0...3, 5...5, 0...1, 0xB9C2D0); s.tint(o, 0...0, 0...5, 1...1, 0xB9C2D0); s.tint(o, 3...3, 0...5, 1...1, 0xB9C2D0); s.tint(o, 1...2, 3...4, 1...1, 0x12141C) }
        // Those who crawl or dig have hands full of blood.
        for b in boxes where (b.color == Mangle.dried || b.color == Mangle.fresh) && size(b).x == 3 && size(b).y == 2 && corner(b).x > corner(h).x { claws(&s, Spot(o: corner(b)), size(b) &* grain, skin: b.color) }
        return s.clay.boxes() }

    /// One figure on its back, head towards +x, so its face looks up.
    static func lying(_ boxes: [Box], seed: Int) -> [Box] { var s = Sculptor(clay: Clay(boxes)); guard let h = boxes.first(where: { skins.contains($0.color) && size($0) == SIMD3(6, 6, 5) }) else { return s.clay.boxes() }
        let skin = h.color, sick = skin == 0xBDF55A, dark = shaded(skin, -2), d = size(h).z * grain, o = corner(h), f = Spot(o: SIMD3(o.x, o.y + 11, o.z), u: SIMD3(0, -1, 0), v: SIMD3(1, 0, 0), w: SIMD3(0, 0, 1))
        // Head: eyes that no longer close, a nose, a mouth fallen open, ears, a parting.
        s.cut(f, 0...11, 6...7, d...(d + 3)); s.cut(f, 0...11, 8...9, (d + 2)...(d + 3)) // the hair thins towards the brow, or it would hide the face
        for u in [1, 8] { s.put(f, u...(u + 2), 4...5, (d - 1)...(d - 1), sick ? 0xD9D6B8 : white); s.put(f, (u + 1)...(u + 1), 5...5, (d - 1)...(d - 1), sick ? 0xB0301C : 0x3B2A20); s.tint(f, u...(u + 2), 3...3, (d - 1)...(d - 1), dark) }
        s.put(f, 5...6, 3...4, d...d, skin); s.put(f, 4...7, 0...1, (d - 1)...(d - 1), ink); s.put(f, 4...7, 1...1, (d - 1)...(d - 1), sick ? teeth : lip)
        for u in [-1, 12] { s.put(f, u...u, 4...7, 3...4, skin); s.put(f, u...u, 5...6, 3...3, dark) }
        for u in 0...11 where (u + seed) % 6 < 2 { s.draw(f, u...u, 7...11, from: d + 4, to: d, shaded(Self.hair(boxes, h), 1)) }
        // Clothes: a buttoned front, a collar, a belt.
        if let trunk = boxes.first(where: { size($0) == SIMD3(9, 7, 5) }) { let t = Spot(o: corner(trunk)), coat = trunk.color, mid = 6, top = 14
            for x in 0...1 { for u in 0...13 { s.draw(Spot(o: t.o, u: t.u, v: SIMD3(1, 0, 0), w: SIMD3(0, 0, 1)), u...u, x...x, from: top, to: 8, sick ? shaded(coat, -4) : 0x4A3326) } }
            let up = Spot(o: t.o, u: SIMD3(0, 1, 0), v: SIMD3(1, 0, 0), w: SIMD3(0, 0, 1)); s.draw(up, mid...(mid + 1), 2...17, from: top, to: 8, shaded(coat, -3)); for v in stride(from: 4, to: 15, by: 4) { s.draw(up, mid...mid, v...(v + 1), from: top, to: 8, sick ? shaded(coat, -5) : white) }
            s.draw(up, 3...10, 15...17, from: top, to: 8, shaded(coat, sick ? -3 : 3))
            if sick { for (u, v) in [(2, 5), (9, 9), (3, 11)] { s.draw(up, u...(u + 2), v...(v + 3), from: top, to: 8, mix(skin, 0x7D9B3C, 0.35)) } } }
        for (i, b) in boxes.enumerated() where i > 0 { let n = size(b) &* grain, q = Spot(o: corner(b))
            if b.color == skin, size(b) == SIMD3(2, 2, 2) { let away = q.o.x > corner(boxes[i - 1]).x; s.tint(q, 1...1, 0...3, away ? 1...3 : 0...2, shaded(skin, -4)); s.cut(q, 1...1, 0...3, away ? 3...3 : 0...0); s.tint(q, 0...3, 0...3, away ? 0...0 : 3...3, dark) }
            else if soles.contains(b.color), size(b) == SIMD3(3, 4, 2) { s.tint(q, 0...(n.y - 1), 0...(n.z - 1), 0...0, 0x8F8878); s.tint(q, 0...(n.y - 1), 1...2, 0...0, 0x6F695D); s.tint(q, 3...4, (n.z - 1)...(n.z - 1), 2...4, 0xB9B2A2) } }
        return s.clay.boxes() }
    private static func hair(_ boxes: [Box], _ h: Box) -> UInt32 { boxes.last { size($0) == SIMD3(3, 6, 2) && corner($0).x >= corner(h).x }?.color ?? 0x42303B }

    // MARK: Faces. The front of a head is 12 wide and 12 high.
    private static func person(_ s: inout Sculptor, _ f: Spot, _ d: Int, skin: UInt32, hair: UInt32, _ seed: Int) { let dark = shaded(skin, -2), look = seed % 12, beard = look == 1 || look == 11, glasses = look == 3 || look == 5 || look == 8, iris: UInt32 = [0x3B2A20, 0x2F5D8A, 0x3E6B45][seed % 3]
        // Temples, hairline and nape.
        s.tint(f, 0...11, 0...9, (d - 1)...(d - 1), skin); s.draw(f, 0...11, 9...9, from: d, to: d - 1, hair); if seed & 1 == 0 { s.draw(f, 0...4, 8...8, from: d, to: d - 1, hair) } else { s.draw(f, 6...11, 8...8, from: d, to: d - 1, hair) }
        for u in [0, 11] { s.tint(f, u...u, 6...9, (d - 5)...(d - 1), hair) }
        // Soft corners, so that a head is no crate.
        for u in [0, 11] { s.cut(f, u...u, 0...0, 0...(d - 1)); s.cut(f, u...u, 12...13, -2...(d + 1)); s.cut(f, u...u, 0...13, -2...(-2)) }; for u in [1, 10] { s.cut(f, u...u, 13...13, -2...(d + 1)) }
        s.cut(f, 0...11, 13...13, (d - 2)...(d + 1)); s.cut(f, 0...11, 13...13, -2...(-1)); s.cut(f, 0...11, 12...12, -2...(-2))
        for u in 0...11 where (u + seed) % 6 < 2 { s.tint(f, u...u, 10...13, -2...(d - 1), shaded(hair, 1)) }
        for u in [-1, 12] { s.put(f, u...u, 3...6, 3...4, skin); s.put(f, u...u, 4...5, 3...3, dark) }
        for u in [1, 8] { s.put(f, u...(u + 2), 4...5, (d - 1)...(d - 1), white); s.put(f, (u + 1)...(u + 1), 4...5, (d - 1)...(d - 1), iris); s.put(f, u...(u + 2), 7...7, (d - 1)...(d - 1), shaded(hair, -1)) }
        s.put(f, 5...6, 3...4, d...d, skin); s.put(f, 5...6, 2...2, (d - 1)...(d - 1), dark)
        if beard { s.tint(f, 0...11, 0...2, (d - 4)...(d - 1), hair); s.tint(f, 4...7, 3...3, (d - 1)...(d - 1), hair) }
        s.put(f, 4...7, 1...1, (d - 1)...(d - 1), lip)
        if glasses { let g: UInt32 = 0x2A2430; for u in [0, 7] { s.put(f, u...(u + 4), 6...6, d...d, g); s.put(f, u...(u + 4), 3...3, d...d, g); s.put(f, u...u, 4...5, d...d, g); s.put(f, (u + 4)...(u + 4), 4...5, d...d, g) }; s.put(f, 5...6, 5...5, d...d, g); for u in [0, 11] { s.tint(f, u...u, 6...6, 4...(d - 1), g) } } }

    private static func helmeted(_ s: inout Sculptor, _ f: Spot, _ d: Int, skin: UInt32) { let dark = shaded(skin, -2), shell: UInt32 = 0xF4F7FB, rim: UInt32 = 0xAEB9CA, strap: UInt32 = 0x2B2F3A
        // The visor becomes goggles; under them is a face.
        s.cut(f, -2...13, 2...7, d...(d + 5)); s.tint(f, 0...11, 0...7, (d - 2)...(d - 1), skin)
        s.put(f, -1...12, 4...7, (d - 1)...d, 0x20242E); for u in [0, 7] { s.put(f, u...(u + 4), 5...6, (d + 1)...(d + 1), 0x3E8FA8, .glass); s.put(f, (u + 1)...(u + 2), 6...6, (d + 1)...(d + 1), 0xC9F1F5, .glass) }
        s.put(f, 5...6, 4...4, (d + 1)...(d + 1), 0x20242E); for u in [-1, 12] { s.put(f, u...u, 5...6, 0...(d - 2), strap) }
        s.put(f, 5...6, 2...3, d...d, skin); s.put(f, 4...7, 1...1, (d - 1)...(d - 1), lip); s.tint(f, 4...7, 0...0, (d - 1)...(d - 1), dark)
        for u in [-1, 12] { s.put(f, u...u, 0...7, 4...5, strap) }; s.put(f, 0...11, -1...(-1), 5...6, strap)
        // Shell: a rim that stands out, a band, a ridge and round shoulders.
        s.tint(f, -4...15, 8...8, -6...(d + 5), rim); s.tint(f, -4...15, 9...11, -6...(d + 5), 0xD9E1EC); for u in [-4, 14] { for w in [-6, d + 4] { s.cut(f, u...(u + 1), 8...11, w...(w + 1)) } }
        s.cut(f, -4...15, 8...11, (d + 2)...(d + 5)) // short at the front: one looks down on them, and there is a face below
        s.tint(f, -2...13, 12...15, -4...(d + 1), shell); s.tint(f, -2...13, 12...12, -4...(d + 1), 0x4D86F0); for u in [-2, 13] { s.cut(f, u...u, 14...15, -4...(d + 1)) }; s.cut(f, -2...13, 15...15, -4...(-4)); s.cut(f, -2...13, 15...15, (d - 1)...(d + 1))
        s.put(f, 4...7, 9...11, (d + 2)...(d + 2), 0x4D86F0); s.put(f, 5...6, 9...10, (d + 3)...(d + 3), shell) }

    private static func rotten(_ s: inout Sculptor, _ f: Spot, _ d: Int, _ high: Int, skin: UInt32, hair: UInt32, _ seed: Int) { let bruise = mix(skin, 0x4F6B2C, 0.62), pale = mix(skin, 0xE8EFC0, 0.5), sore: UInt32 = 0x8E2A2C
        s.tint(f, 0...11, 0...9, (d - 1)...(d - 1), skin, glow: 40)
        for u in [0, 11] { s.cut(f, u...u, 0...1, 0...(d - 1)); s.cut(f, u...u, (high - 1)...(high + 1), -2...(d - 1)) }
        // Tufts, with bald scalp between them.
        let top = high; for u in 0...11 { let tuft = (u * 5 + seed) % 7; if tuft < 3 { s.put(f, u...u, (top - 2)...(top + (tuft == 0 ? 1 : 0)), -2...(2 + tuft * 2), tuft == 1 ? shaded(hair, 2) : hair) } else if tuft > 4 { s.cut(f, u...u, 4...7, -2...(-1)); s.draw(f, u...u, 4...(top - 3), from: -2, to: 1, bruise) } }
        for u in [1, 2, 8] { s.put(f, u...u, 9...(top - 1), (d - 1)...(d - 1), hair) }
        // Sunken sockets; one eye glares, the other has gone milky.
        let bad = seed % 2 == 0 ? 1 : 8; for u in [1, 8] { s.tint(f, (u - 1)...(u + 3), 4...8, (d - 1)...(d - 1), bruise); s.tint(f, u...(u + 2), 4...4, (d - 1)...(d - 1), mix(bruise, ink, 0.45)); s.put(f, u...(u + 2), 5...7, (d - 1)...(d - 1), u == bad ? 0xD9D6B8 : white, glow: 60)
            s.put(f, (u + 1)...(u + 1), 5...6, (d - 1)...(d - 1), u == bad ? 0x9C8F6A : 0xFF3A1E, glow: u == bad ? 0 : 210); s.put(f, u...(u + 2), 8...8, (d - 1)...(d - 1), mix(bruise, ink, 0.6)) }
        s.put(f, 5...6, 5...6, d...d, skin); s.put(f, 5...6, 4...4, (d - 1)...(d - 1), ink)
        // The mouth hangs open: gums, single teeth, blood that dried on the chin.
        s.put(f, 2...9, 0...3, (d - 2)...(d - 1), sore); s.cut(f, 3...8, 0...2, (d - 1)...(d - 1)); s.put(f, 3...8, 0...2, (d - 2)...(d - 2), ink)
        for u in [3, 5, 8] { s.put(f, u...u, 1...2, (d - 1)...(d - 1), teeth) }; for u in [4, 7] { s.put(f, u...u, 0...0, (d - 1)...(d - 1), teeth) }
        // A cheek torn down to the muscle, an ear left of two.
        let cheek = bad == 1 ? 11 : 0; s.tint(f, cheek...cheek, 1...4, (d - 6)...(d - 2), 0xA5121C); s.tint(f, cheek...cheek, 2...2, (d - 6)...(d - 3), 0xD4606C); s.tint(f, cheek...cheek, 4...4, (d - 5)...(d - 4), teeth)
        let ear = bad == 1 ? -1 : 12; s.put(f, ear...ear, 4...7, 3...4, pale); s.put(f, ear...ear, 5...5, 3...3, bruise) }

    /// A yellow protective suit: a face behind the window, two filters, a zip, a bright band, tanks with straps, fingers.
    private static func suited(_ s: inout Sculptor, _ boxes: [Box]) { for b in boxes { let o = Spot(o: corner(b)), n = size(b) &* grain, at = (n.x, n.y, n.z), all = 0...(n.y - 1), up = 0...(n.z - 1), out = 0...(n.x - 1)
        switch (b.color, at) {
        case (0x25455C, (2, 12, 6)): let face: UInt32 = 0xB9805A; s.tint(o, 1...10, 0...3, 1...1, face); for u in [2, 7] { s.tint(o, u...(u + 2), 1...2, 1...1, white); s.tint(o, (u + 1)...(u + 1), 1...2, 1...1, 0x3B2A20); s.tint(o, u...(u + 2), 3...3, 1...1, 0x42303B) }
        case (0x515B44, (4, 8, 4)): for u in [0, 5] { s.tint(o, u...(u + 2), up, 2...3, 0x262C22); s.tint(o, (u + 1)...(u + 1), 1...2, 3...3, 0xAEB89E) }; for v in [0, 3] { for u in [0, 7] { s.cut(o, u...u, v...v, 3...3) } }
        case (0xFFCF16, (16, 20, 14)): for u in [0, 19] { for w in [0, 15] { s.cut(o, u...u, up, w...w) } }; s.tint(o, all, 0...1, out, 0xC99712); s.tint(o, 9...10, up, 0...0, 0xC99712)
        case (0xBDCED7, (8, 6, 16)): for u in [0, 5] { s.cut(o, u...u, up, 0...0) }; s.tint(o, all, 14...15, out, 0x8FA3AE); s.tint(o, all, 0...1, out, 0x8FA3AE); s.tint(o, 2...3, 11...12, 0...0, 0xC4412E)
        case (0xFFD328, (8, 12, 10)): s.draw(o, 5...6, up, from: 9, to: 6, 0xA87C10); s.draw(o, all, 3...4, from: 9, to: 6, 0xE9EEF0); s.draw(o, 8...10, 6...8, from: 9, to: 6, 0xC99712)
        case (0x211E30, (4, 4, 4)) where o.o.x > 0: for v in [1, 3] { s.tint(o, all, v...v, 1...3, 0x4C475C) }
        case (0x211E30, (6, 4, 2)): s.tint(o, all, 0...0, out, 0x6B675F); s.tint(o, 1...2, 1...1, 3...4, 0x4C475C)
        case (0xBE9D1E, (6, 4, 8)): s.draw(o, all, 0...1, from: n.x, to: 0, 0x8E7414); if o.o.z < 8 { s.draw(o, all, 5...6, from: n.x, to: 0, 0xE9EEF0) }
        case (0x315467, (22, 4, 4)): for w in stride(from: 4, to: 20, by: 4) { s.tint(o, all, up, w...(w + 1), 0x223B49) }; for u in [0, 3] { s.cut(o, u...u, 0...0, 6...(n.x - 1)) }
        default: break } } }

    /// Eyes with a glint, a nose, a mouth with a tongue, pointed ears, toes, a tag on the collar.
    private static func dog(_ s: inout Sculptor, _ boxes: [Box]) { let coat: UInt32 = 0xED973F, cream: UInt32 = 0xFFF2CE; for b in boxes { let o = Spot(o: corner(b)), n = size(b) &* grain
        switch (b.color, (n.x, n.y, n.z)) {
        case (0x211E30, (2, 2, 2)): s.tint(o, 0...1, 0...1, 0...1, 0x2B1B14); s.tint(o, 1...1, 1...1, 0...1, white)
        case (0x211E30, (2, 4, 2)): s.cut(o, 0...0, 0...0, 1...1); s.cut(o, 3...3, 0...0, 1...1); s.tint(o, 1...1, 1...1, 0...1, 0x6B6478)
        case (cream, (4, 8, 4)): s.draw(o, 1...6, 1...1, from: 3, to: 2, 0x3A2420); s.draw(o, 3...4, 0...1, from: 3, to: 2, 0xE0707C); for u in [0, 7] { s.cut(o, u...u, 0...0, 3...3) }
        case (coat, (4, 4, 4)): let outer = o.o.y < 0 ? 0 : 3; s.cut(o, outer...outer, 3...3, 0...3); s.cut(o, 0...3, 3...3, 3...3)
        case (cream, (6, 4, 2)): s.tint(o, 1...1, 0...1, 4...5, 0xB9A27C); s.tint(o, 3...3, 0...1, 4...5, 0xB9A27C)
        case (0xBA4141, _) where n.y == 12: s.put(o, 5...6, -1...0, n.x...n.x, 0xE8C04A, .metal)
        case (coat, _) where n.x >= 10 && n.y == 12: for w in stride(from: 1, to: n.x - 1, by: 4) { s.tint(o, 4...7, (n.z - 1)...(n.z - 1), w...(w + 1), 0xD27E34) }
        default: break } } }

    // MARK: Bodies
    private static func torso(_ s: inout Sculptor, _ boxes: [Box], belt: Int, neck: Int, _ sort: Sort, _ seed: Int) {
        let chest = boxes.filter { let n = size($0); return n.x == 4 && n.y == 6 && corner($0).z >= belt && corner($0).z < neck }; guard let low = chest.first(where: { size($0).z >= 2 && corner($0).z == belt }) ?? chest.first, let up = chest.max(by: { size($0).z < size($1).z }) else { return }
        let coat = up.color, b = Spot(o: corner(low)), t = Spot(o: SIMD3(corner(up).x, corner(up).y, belt)), n = neck - belt, dark = shaded(coat, -2), deep = shaded(coat, -4), light = shaded(coat, 3)
        switch sort {
        case .civilian: // Collar, a row of buttons, two pockets, a belt with a buckle, a hem.
            s.draw(t, 0...11, 0...(n - 1), from: 8, to: 7, coat); s.draw(b, 0...11, 0...1, from: 9, to: 7, 0x4A3326); s.draw(b, 0...11, 0...1, from: -1, to: 0, 0x4A3326); for u in [0, 11] { s.tint(b, u...u, 0...1, 0...7, 0x4A3326) }; s.draw(b, 5...6, 0...1, from: 9, to: 7, 0xD9B45A)
            s.draw(b, 0...11, 2...2, from: 9, to: 7, dark); s.draw(b, 0...11, 2...2, from: -1, to: 0, dark)
            s.draw(t, 5...6, 3...(n - 1), from: 9, to: 7, dark); for v in stride(from: 4, to: n - 3, by: 3) { s.draw(t, 6...6, v...(v + 1), from: 9, to: 7, white) }
            s.draw(t, 4...7, (n - 3)...(n - 1), from: 9, to: 7, white); s.draw(t, 5...6, (n - 4)...(n - 4), from: 9, to: 7, white); for (u, v) in [(3, n - 1), (3, n - 2), (4, n - 3), (8, n - 1), (8, n - 2), (7, n - 3)] { s.draw(t, u...u, v...v, from: 9, to: 7, light) }
            for u in [1, 8] { s.draw(t, u...(u + 2), 7...9, from: 9, to: 7, dark); s.draw(t, u...(u + 2), 10...10, from: 9, to: 7, light) }
            s.draw(t, 5...6, 3...(n - 1), from: -1, to: 0, dark); s.draw(t, 0...11, (n - 2)...(n - 1), from: -1, to: 0, light)
        case .soldier: // Straps over the shoulders, pouches with flaps, belt, pack with a roll.
            s.draw(b, 0...11, 0...1, from: 11, to: 6, 0x3B3326); s.draw(b, 5...6, 0...1, from: 11, to: 6, 0xB9BFC8, .metal)
            let g = Spot(o: SIMD3(corner(up).x, corner(up).y, belt)); s.draw(g, 1...10, 3...(n - 2), from: 9, to: 7, 0x46587F); for v in [6, 10] { s.draw(g, 1...10, v...v, from: 9, to: 7, 0x2C3A5C) }; for u in [1, 9] { s.tint(g, u...(u + 1), 12...(n - 1), 0...8, 0x3A4A6E); s.put(g, u...(u + 1), n...n, 0...7, 0x3A4A6E) }
            for p in boxes where p.color == 0x958957 { let o = Spot(o: corner(p)); s.tint(o, 0...3, 5...7, 0...3, 0xB5A974); s.tint(o, 0...3, 5...5, 3...3, 0x6E6540); s.put(o, 1...2, 4...4, 3...3, 0x3D3823); s.cut(o, 3...3, 0...7, 3...3); s.tint(o, 0...3, 0...0, 0...3, 0x6E6540) }
            for p in boxes where p.color == 0x192138 { let o = Spot(o: corner(p)); s.draw(o, 2...13, 7...7, from: 0, to: 1, 0x3A4A6E); for u in [4, 11] { s.draw(o, u...(u + 1), 0...7, from: 0, to: 1, 0x958957); s.put(o, u...u, 3...4, -1...(-1), 0xB9BFC8, .metal) }; for u in [0, 15] { s.cut(o, u...u, 0...0, 0...1); s.cut(o, u...u, 11...11, 0...1) } }
            for p in boxes where p.color == 0x2C3A62 { let o = Spot(o: corner(p)); for u in [2, 8] { s.tint(o, u...(u + 1), 0...3, 0...3, 0x958957) }; s.tint(o, 0...0, 1...2, 1...2, 0x8A97BD); s.tint(o, 11...11, 1...2, 1...2, 0x8A97BD) }
        case .sick: // A shirt in rags: frayed at the hem, torn open over ribs, a wound that is still wet.
            let bare = mix(0xBDF55A, 0x7D9B3C, 0.35), rib = mix(0xBDF55A, 0xF0E8CE, 0.6)
            for u in 0...11 { let drop = (u * 7 + seed * 3) % 5; if drop < 2 { s.draw(b, u...u, 0...(1 + drop), from: 11, to: 7, shaded(coat, -4)) } else if drop == 4 { s.draw(b, u...u, 0...2, from: 11, to: 7, bare) } }
            let side = seed % 2 == 0 ? 6 : 1; s.draw(t, side...(side + 4), 7...12, from: 9, to: 7, bare); for v in [8, 10, 12] { s.draw(t, side...(side + 3), v...v, from: 9, to: 7, rib); s.draw(t, side...(side + 3), (v - 1)...(v - 1), from: 9, to: 7, mix(bare, ink, 0.35)) }
            s.draw(t, (side - 1)...(side - 1), 8...11, from: 9, to: 7, deep); s.draw(t, (side + 5)...(side + 5), 7...10, from: 9, to: 7, deep)
            s.draw(t, 4...7, (n - 2)...(n - 1), from: 9, to: 7, bare); let wound = side == 6 ? 2 : 8; s.draw(t, wound...(wound + 2), 5...8, from: 9, to: 7, 0x6A0A14); s.draw(t, (wound + 1)...(wound + 1), 3...7, from: 9, to: 7, 0xB80F1A)
            for (u, v) in [(3, 5), (4, 7), (8, 4), (7, 9)] { s.draw(t, u...(u + 1), v...(v + 3), from: -2, to: 2, u == 3 ? bare : deep) } } }

    /// Legs have thighs, knees and shins; shoes have a sole, a toe and laces.
    private static func legs(_ s: inout Sculptor, _ boxes: [Box], belt: Int, _ sort: Sort, _ seed: Int) {
        for (i, b) in boxes.enumerated() where soles.contains(b.color) && size(b).z == 1 && size(b).y == 2 && corner(b).z < belt { let shoe = Spot(o: corner(b)), long = size(b).x * grain, colour = b.color
            guard i > 0 else { continue }; let shin = boxes[i - 1], leg = shin.color, at = Spot(o: SIMD3(corner(shin).x, corner(shin).y, corner(b).z)), knee = corner(shin).z + size(shin).z * grain - corner(b).z, wide = size(shin).x * grain
            switch sort {
            case .soldier: s.tint(shoe, 0...3, 1...1, 0...(long - 1), 0x2A2733); s.tint(shoe, 0...3, 0...0, 0...(long - 1), 0x6B675F); s.tint(at, 0...3, 2...4, 0...(wide - 1), 0x2A2733); s.draw(at, 1...2, 2...4, from: wide, to: 0, 0x57525F); s.tint(at, 0...3, 5...5, 0...(wide - 1), 0x3A4A6E)
                s.put(at, 0...3, (knee - 2)...(knee + 1), wide...wide, 0x4B5468); s.put(at, 1...2, (knee - 1)...knee, wide...wide, 0x7D8AA6)
            case .civilian: s.tint(shoe, 0...3, 0...0, 0...(long - 1), 0x8F8878); s.tint(shoe, 0...3, 1...1, 0...(long - 1), shaded(colour, 1)); s.tint(shoe, 1...2, 1...1, (long - 3)...(long - 3), white); s.cut(shoe, 0...0, 1...1, (long - 1)...(long - 1)); s.cut(shoe, 3...3, 1...1, (long - 1)...(long - 1))
                s.tint(at, 0...3, 2...2, 0...(wide - 1), shaded(leg, -3)); s.draw(at, 1...2, knee...knee, from: wide + 1, to: 0, shaded(leg, -2)); s.tint(at, 0...0, 6...(belt - 4), 1...1, shaded(leg, -2)); s.tint(at, 3...3, 6...(belt - 4), 1...1, shaded(leg, -2))
            case .sick: s.tint(shoe, 0...3, 0...0, 0...(long - 1), 0x6D6552); if i % 2 == seed % 2 { s.tint(shoe, 0...3, 0...1, 3...(long - 1), 0xA9D450); for u in [1, 3] { s.cut(shoe, u...u, 0...1, (long - 1)...(long - 1)) } } // one shoe is lost, toes and all
                for u in 0...3 { let hem = (u * 3 + i) % 3; s.tint(at, u...u, 2...(2 + hem), 0...(wide - 1), hem == 0 ? shaded(leg, -4) : 0xA9D450) }
                s.draw(at, 0...3, (knee - 1)...(knee + 1), from: wide + 1, to: 0, 0xA9D450); s.draw(at, 1...2, (knee - 1)...knee, from: wide + 1, to: 0, i % 2 == 0 ? 0x8E1A20 : 0x86A83E) } } }

    /// Every hand gets fingers along the way it points, and a cuff behind it.
    private static func hands(_ s: inout Sculptor, _ boxes: [Box], belt: Int, skin: UInt32, _ sort: Sort, front: Int) {
        for (i, b) in boxes.enumerated() where i > 0 && size(b).y == 2 && corner(b).z >= belt - 4 && b.material == .matte && (sort == .soldier ? b.color == 0x211E30 && size(b).x == 2 : b.color == skin) { let sleeve = boxes[i - 1], n = size(b) &* grain, o = Spot(o: corner(b)), dark = sort == .soldier ? 0x5E4F36 : shaded(skin, -3)
            let reach = Spot(o: corner(sleeve)), m = size(sleeve) &* grain, level = size(sleeve).x >= size(sleeve).z
            if sort == .sick { claws(&s, o, n, skin: skin)
                for u in 0...3 { let f = (u * 5 + i) % 3; s.tint(reach, u...u, 0...(m.z - 1), (m.x - 1 - f)...(m.x - 1), f == 0 ? shaded(sleeve.color, -4) : skin) }
                s.tint(reach, 0...3, (m.z - 1)...(m.z - 1), 2...3, 0x8E1A20) }
            else { let tip = max(1, n.x / 2); if sort == .soldier { s.tint(o, 0...(n.y - 1), 0...(n.z - 1), 0...(n.x - 1), 0xA58C62, on: .matte) } // tan gloves, so that they stand out from the rifle
                if level { for v in stride(from: 1, to: n.z, by: 2) { s.tint(o, 0...3, v...v, tip...(n.x - 1), dark) }; for u in [1] { s.tint(o, u...u, (n.z - 1)...(n.z - 1), tip...(n.x - 1), dark) }; s.tint(reach, 0...3, 0...(m.z - 1), (m.x - 1)...(m.x - 1), sort == .soldier ? 0x3A4A6E : shaded(sleeve.color, -2)) }
                else { for w in stride(from: 1, to: n.x, by: 2) { s.tint(o, 0...3, 0...1, w...w, dark) }; s.tint(o, 1...1, 0...1, 0...(n.x - 1), dark); s.tint(reach, 0...3, 0...0, 0...(m.x - 1), shaded(sleeve.color, -2)) } } } }

    /// Fingers with gaps between them, a thumb, horny nails. A hand taller than long hangs from the wrist, any other points forward.
    private static func claws(_ s: inout Sculptor, _ o: Spot, _ n: SIMD3<Int>, skin: UInt32) { let nail = mix(skin, 0x3A2E18, 0.55), dark = shaded(skin, -3), end = n.x - 1
        if n.z > n.x { let half = n.z / 2; for w in stride(from: 1, to: end, by: 3) { s.cut(o, 0...3, 0...(half - 1), w...w); s.tint(o, 0...3, half...half, w...w, dark) }
            s.cut(o, 1...1, 0...(half - 1), 0...end); s.cut(o, 0...0, 0...1, 0...end); s.tint(o, 2...3, 0...0, 0...end, nail); s.tint(o, 0...0, 2...2, 0...end, nail) }
        else { let tip = n.x / 2; s.cut(o, 1...1, 0...(n.z - 1), tip...end); s.tint(o, 1...1, (n.z - 1)...(n.z - 1), (tip - 1)...(tip - 1), dark); s.cut(o, 0...0, 0...(n.z - 1), end...end); s.tint(o, 2...3, 0...(n.z - 1), end...end, nail); s.tint(o, 0...0, 0...(n.z - 1), (end - 1)...(end - 1), nail) } }

    /// Butt, receiver, magazine, handguard and barrel, a sight on top.
    private static func rifle(_ s: inout Sculptor, _ boxes: [Box]) { let gun = boxes.filter { $0.material == .metal }; guard let muzzle = gun.max(by: { $0.high.x < $1.high.x }), let butt = gun.min(by: { $0.low.x < $1.low.x }), gun.count >= 5 else { return }
        let m = Spot(o: corner(muzzle)), n = size(muzzle) &* grain, black: UInt32 = 0x17171D, grey: UInt32 = 0x4A5160
        s.cut(m, 0...3, 0...(n.z - 1), 0...(n.x - 1)); s.put(m, 1...2, 1...2, 0...(n.x - 1), grey, .metal); s.put(m, 1...2, 0...3, (n.x - 2)...(n.x - 1), black, .metal); s.put(m, 1...1, 3...3, 1...1, black, .metal)
        let k = Spot(o: corner(butt)), q = size(butt) &* grain; s.tint(k, 0...(q.y - 1), 0...(q.z - 1), 0...1, black, .metal); s.tint(k, 0...(q.y - 1), 0...(q.z - 1), 2...(q.x - 3), 0x59637A, .metal); s.cut(k, 0...(q.y - 1), 0...2, 3...(q.x - 4))
        for b in gun where b.color == 0x202A38 { let o = Spot(o: corner(b)), z = size(b) &* grain; s.tint(o, 0...(z.y - 1), 0...(z.z - 1), 0...(z.x - 1), black, .metal, on: .metal); s.tint(o, 0...(z.y - 1), (z.z - 1)...(z.z - 1), 0...(z.x - 1), 0x6A7488, .metal, on: .metal)
            if corner(b).x + z.x == corner(muzzle).x { for w in stride(from: 1, to: z.x - 1, by: 2) { s.tint(o, 0...(z.y - 1), 3...4, w...w, grey, .metal, on: .metal) } } }
        for b in gun where b.color == 0x344256 { let o = Spot(o: corner(b)), z = size(b) &* grain; s.tint(o, 0...3, 0...5, 0...(z.x - 1), 0x596377, .metal); for v in [1, 3] { s.tint(o, 0...3, v...v, 0...(z.x - 1), 0x343C4C, .metal) } }
        for b in gun where b.color == 0x768996 { let o = Spot(o: corner(b)), z = size(b) &* grain; s.tint(o, 0...3, 0...(z.z - 1), 0...(z.x - 1), black, .metal); s.tint(o, 0...3, 0...(z.z - 1), (z.x - 1)...(z.x - 1), 0x5FC4D8, .glass); s.cut(o, 0...0, 0...(z.z - 1), 0...(z.x - 1)); s.cut(o, 3...3, 0...(z.z - 1), 0...(z.x - 1)) } }
}

import simd

/// The same figures at twice the grain, for the closest zooms. A figure is never drawn anew: its boxes are cut into cells of half a texel, and each part is worked over where it is,
/// so pose, proportions and outline stay those of the coarse one. Works on figures that face +x with their left side towards -y, or lie along +x.
public enum FineFigure {
    /// Cells per texel.
    public static let grain = 2
    static func mix(_ a: UInt32, _ b: UInt32, _ t: Float) -> UInt32 { var o: UInt32 = 0; for s: UInt32 in [0, 8, 16] { let x = Float(a >> s & 255), y = Float(b >> s & 255); o |= UInt32(x + (y - x) * t) << s }; return o }

    static let ink: UInt32 = 0x1C1720, white: UInt32 = 0xF6F1E4, teeth: UInt32 = 0xF1E7BE
    private static let glare: UInt32 = 0xE0301C, cup: UInt32 = 0xFFF0D1
    private static let skins: Set<UInt32> = [0xFFCE9B, 0xCB825A, 0xF6B682, 0x96553D, 0xBDF55A]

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
    }

    static func size(_ b: Box) -> SIMD3<Int> { let d = (b.high - b.low).rounded(.toNearestOrAwayFromZero); return SIMD3<Int>(Int(d.x), Int(d.y), Int(d.z)) }
    static func corner(_ b: Box) -> SIMD3<Int> { let p = (b.low * Float(grain)).rounded(.toNearestOrAwayFromZero); return SIMD3(Int(p.x), Int(p.y), Int(p.z)) }

    /// What the finer figure is made from: the coarse one as it is drawn. Made only when somebody looks closely.
    /// `wreck`: what was done to the figure, at any scale; the coarse boxes are those before it.
    public struct Recipe: Sendable, Equatable { public typealias Wreck = @Sendable (_ boxes: [Box], _ scale: Float) -> [Box]
        public var coarse: [Box], lies: Bool, wreck: Wreck?
        /// The coarse figure is drawn on whole texels, whatever its boxes say; the finer one starts from what is seen.
        public init(coarse: [Box], lies: Bool = false, wreck: Wreck? = nil) { (self.coarse, self.lies, self.wreck) = (Self.drawn(coarse), lies, wreck) }
        private static func drawn(_ b: [Box]) -> [Box] { b.map { var b = $0; for k in 0..<3 { let a = b.low[k].rounded(); b.high[k] = max(b.high[k].rounded(), a + 1); b.low[k] = a }; return b } }
        /// Two wrecks cannot be compared, but no two share a model's name, and recipes are kept by it.
        public static func == (a: Recipe, b: Recipe) -> Bool { a.lies == b.lies && (a.wreck == nil) == (b.wreck == nil) && a.coarse == b.coarse }
        public func boxes() -> [Box] { let whole = lies ? FineFigure.lying(coarse) : FineFigure.upright(coarse); guard let wreck else { return whole }
            let twice = coarse.map { var b = $0; b.low *= Float(grain); b.high *= Float(grain); return b }
            // A crawler or feeder is made hurt: nothing was done to it afterwards, and its boxes stand on half texels.
            return FineFigure.wounded(whole, plain: coarse, Self.drawn(wreck(coarse, 1)) == coarse ? twice : wreck(twice, Float(grain))) } }

    /// Puts the wounds of a wrecked figure on the finer one. Where the wreck left the plain figure alone the finer one shows, dried blood stains it, and everything else is the wreck's.
    static func wounded(_ whole: [Box], plain: [Box], _ wreck: [Box]) -> [Box] {
        let fine = Clay(whole, grain: 1), before = Clay(plain), after = Clay(wreck, grain: 1); var out = after; let n = out.cells.count, layer = Clay.side * Clay.side; var hurt = [Bool](repeating: false, count: n)
        func colour(_ v: UInt64) -> UInt32 { UInt32(v & 0xFFFFFF) }
        for i in 0..<n { if after.cells[i] == before.cells[i] { out.cells[i] = fine.cells[i] }
            else if after.cells[i] != 0, colour(after.cells[i]) == Mangle.dried { let f = fine.cells[i], c = colour(f); if f == 0 || c == teeth || c == ink || c == white || c == glare { out.cells[i] = f } }
            else { hurt[i] = true } }
        // A finger beside the old hand is as bloody as the hand.
        for i in Clay.side..<n where before.cells[i] == 0 && after.cells[i] == 0 && fine.cells[i] != 0 && colour(after.cells[i - Clay.side]) == Mangle.dried { out.cells[i] = after.cells[i - Clay.side] }
        // Fine work next to a wound would hang in the air or fall to crumbs: there the wreck's own shape stands.
        let near = [1, -1, Clay.side, -Clay.side, layer, -layer]
        for i in 3 * layer..<(n - 3 * layer) where !hurt[i] && (fine.cells[i] == 0) != (before.cells[i] == 0) { if near.contains(where: { hurt[i + $0] || hurt[i + 2 * $0] || hurt[i + 3 * $0] }) { out.cells[i] = after.cells[i] } }
        return out.boxes() }

    // Only what one looks at gets finer: the face, the hands, the rifle. Everything else stays the coarse figure's, in its plain colours.

    /// One figure that stands, walks or runs. The result is in cells: twice as large as the coarse figure.
    static func upright(_ boxes: [Box]) -> [Box] {
        var s = Sculptor(clay: Clay(boxes)); guard let h = boxes.first(where: { skins.contains($0.color) && size($0).y == 6 && size($0).x >= 5 && size($0).z >= 5 }) else { return s.clay.boxes() }
        // Only the rifle has a stock. A crown has more metal pieces than a gun.
        let skin = h.color, sick = skin == 0xBDF55A, gun = boxes.filter { $0.material == .metal }, armed = gun.count >= 5 && gun.contains { size($0) == SIMD3(5, 3, 4) }, f = Spot(o: corner(h)), d = size(h).x * grain
        // The helmet's visor and the front of its brim go: one looks down on them, and there is a face below.
        if armed { s.cut(f, -2...13, 2...7, d...(d + 5)); s.cut(f, -4...15, 8...9, d...(d + 5)); s.cut(f, -4...15, 10...11, (d + 2)...(d + 5)) }
        s.tint(f, 0...11, 0...(armed ? 9 : 7), (d - 2)...(d - 1), skin, glow: sick ? 40 : 0); face(&s, f, d - 1, skin: skin)
        // Eyes and mouth that stand out of the coarse face would hide the finer one; what somebody is chewing on stays.
        if sick { for u in 0...11 { for v in 0...9 { for w in d...(d + 3) where [0xFF5C38, ink, Mangle.dried, Mangle.fresh].contains(UInt32(s.clay[f(u, v, w)] & 0xFFFFFF)) { s.cut(f, u...u, v...v, w...w) } } } }
        // From the front hand on a rifle to the elbow behind it is one long box; its far end is the hand.
        let reach = armed ? boxes.first { size($0) == SIMD3(2, 7, 2) && $0.material == .matte } : nil
        if let reach { s.tint(Spot(o: corner(reach)), 10...13, 0...3, 0...3, skin, on: .matte) }
        // Fingers around a cup, with something in it.
        if let c = boxes.first(where: { $0.color == cup && size($0) == SIMD3(2, 2, 2) }) { let o = Spot(o: corner(c)); s.cut(o, 3...3, 0...3, 0...3); s.put(o, 3...3, 0...2, 0...1, skin); s.tint(o, 1...1, 3...3, 1...2, 0x5A3A2A) }
        for b in boxes where size(b).y == 2 && b.material == .matte && corner(b) != corner(h) { let o = Spot(o: corner(b)), n = size(b) &* grain
            if armed { if b.color == 0x211E30, size(b) == SIMD3(2, 2, 2) { s.tint(o, 0...3, 0...3, 0...3, skin, on: .matte) } }
            else if b.color == skin || b.color == Mangle.dried || b.color == Mangle.fresh, sick { claw(&s, o, n) }
            else if b.color == skin { s.tint(o, 0...3, 1...1, (n.x / 2)...(n.x - 1), mix(skin, ink, 0.35)) } }
        if armed { rifle(&s, gun) }
        return s.clay.boxes() }

    /// One figure on its back, head towards +x, so its face looks up.
    static func lying(_ boxes: [Box]) -> [Box] { var s = Sculptor(clay: Clay(boxes)); guard let h = boxes.first(where: { skins.contains($0.color) && size($0) == SIMD3(6, 6, 5) }) else { return s.clay.boxes() }
        let d = size(h).z * grain, o = corner(h), f = Spot(o: SIMD3(o.x, o.y + 11, o.z), u: SIMD3(0, -1, 0), v: SIMD3(1, 0, 0), w: SIMD3(0, 0, 1))
        s.cut(f, 0...11, 6...7, d...(d + 3)) // the hair starts behind the brow, or it would hide the face
        if h.color == 0xBDF55A { face(&s, f, d - 1, skin: h.color) } else { for u in [1, 8] { s.put(f, u...(u + 2), 4...4, d - 1...d - 1, ink) }; s.put(f, 4...7, 1...2, d - 1...d - 1, ink) } // eyes shut, mouth open
        return s.clay.boxes() }

    /// Two eyes and a hint of a mouth; the sick glare and show their teeth. A face is 12 wide and 12 high, `w` its front.
    private static func face(_ s: inout Sculptor, _ f: Spot, _ w: Int, skin: UInt32) { let sick = skin == 0xBDF55A
        let v = sick ? 6 : 4; for u in [1, 8] { s.put(f, u...(u + 2), v...(v + (sick ? 2 : 1)), w...w, white, glow: sick ? 60 : 0); s.put(f, (u + 1)...(u + 1), v...(v + 1), w...w, sick ? glare : ink, glow: sick ? 210 : 0) }
        guard sick else { s.put(f, 4...7, 1...1, w...w, mix(skin, 0x6A2420, 0.5)); s.put(f, 5...6, 3...3, w...w, mix(skin, 0x6A2420, 0.25)); return }
        s.put(f, 2...9, 1...4, w...w, ink); for u in [3, 7] { s.put(f, u...(u + 1), 3...4, w...w, teeth) }; s.put(f, 5...6, 1...2, w...w, teeth) }

    /// Three short fingers on a hand one cell wider than the old one. A hand taller than long hangs from the wrist, any other points forward.
    private static func claw(_ s: inout Sculptor, _ o: Spot, _ n: SIMD3<Int>) { let hangs = n.z > n.x, v = 0...(hangs ? n.z / 2 - 1 : n.z - 1), w = (hangs ? 0 : n.x / 2)...(n.x - 1), c = s.clay[o(0, 0, n.x - 1)]
        s.put(o, 4...4, v, w, UInt32(c & 0xFFFFFF), glow: UInt8(c >> 32 & 255)); for u in [1, 3] { s.cut(o, u...u, hangs ? 0...1 : v, hangs ? w : (n.x - 2)...(n.x - 1)) } }

    /// A thin barrel and a stock cut free below, so that it is a rifle and no beam.
    private static func rifle(_ s: inout Sculptor, _ gun: [Box]) { guard let muzzle = gun.max(by: { $0.high.x < $1.high.x }), let butt = gun.min(by: { $0.low.x < $1.low.x }) else { return }
        let m = Spot(o: corner(muzzle)), n = size(muzzle) &* grain; for u in [0, 3] { s.cut(m, u...u, 0...(n.z - 1), 0...(n.x - 1)) }; for v in [0, n.z - 1] { s.cut(m, 0...3, v...v, 0...(n.x - 3)) }
        let q = size(butt) &* grain; s.cut(Spot(o: corner(butt)), 0...(q.y - 1), 0...2, 3...(q.x - 4)) }
}

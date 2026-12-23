import simd

/// Turns whole figures into the sick, the eaten and the crawling. Works on the boxes of a figure that faces +x with its left side towards -y, in texels.
/// Nothing here is chance: the same number always makes the same wreck, and the numbers are chosen so that neighbours differ in the big shapes, not in specks.
public enum Mangle {
    /// Ways to be sick, and ways a body can lie eaten.
    public static let sickLooks = 8, eatenLooks = 4
    /// Whole, belly open, ribs open, half gone, bones.
    public static let eatenStages = 5
    /// Colours of a figure's cloth and skin.
    public struct Dress: Sendable { public var coat, trousers, skin, hair: UInt32; public init(coat: UInt32, trousers: UInt32, skin: UInt32, hair: UInt32) { (self.coat, self.trousers, self.skin, self.hair) = (coat, trousers, skin, hair) } }

    static let flesh: UInt32 = 0xA5121C, deep: UInt32 = 0x6A0A14, gut: UInt32 = 0xD4606C, gutDark: UInt32 = 0xA83244, bone: UInt32 = 0xF0E8CE, oldBone: UInt32 = 0xCFC39E, dried: UInt32 = 0x5C1014, fresh: UInt32 = 0xB80F1A, ink: UInt32 = 0x1C1720

    private struct Carver { var boxes: [Box]; let s: Float, m: Bool
        init(_ b: [Box], scale: Float = 1, mirrored: Bool = false) { (boxes, s, m) = (b, scale, mirrored) }
        private func region(_ x: ClosedRange<Float>, _ y: ClosedRange<Float>, _ z: ClosedRange<Float>) -> (SIMD3<Float>, SIMD3<Float>) { let y = m ? -y.upperBound ... -y.lowerBound : y
            return (SIMD3(x.lowerBound, y.lowerBound, z.lowerBound) * s, SIMD3(x.upperBound, y.upperBound, z.upperBound) * s) }
        /// What lies in the region is taken out, or given a colour.
        private mutating func split(_ r: (SIMD3<Float>, SIMD3<Float>), _ inside: UInt32?) { var out: [Box] = []; out.reserveCapacity(boxes.count + 8)
            for b in boxes { let lo = simd_max(b.low, r.0), hi = simd_min(b.high, r.1); guard all(hi .> lo + 0.01) else { out.append(b); continue }; var rest = b
                for a in 0..<3 { if rest.low[a] < lo[a] { var p = rest; p.high[a] = lo[a]; out.append(p); rest.low[a] = lo[a] }; if rest.high[a] > hi[a] { var p = rest; p.low[a] = hi[a]; out.append(p); rest.high[a] = hi[a] } }
                if let inside { rest.color = inside; rest.emission = 0; out.append(rest) } }
            boxes = out }
        mutating func cut(_ x: ClosedRange<Float>, _ y: ClosedRange<Float>, _ z: ClosedRange<Float>) { split(region(x, y, z), nil) }
        mutating func tint(_ x: ClosedRange<Float>, _ y: ClosedRange<Float>, _ z: ClosedRange<Float>, _ c: UInt32) { split(region(x, y, z), c) }
        mutating func add(_ x: Float, _ y: Float, _ z: Float, _ w: Float, _ d: Float, _ h: Float, _ c: UInt32, glow: UInt8 = 0) { let r = region(x...(x + w), y...(y + d), z...(z + h)); boxes.append(.init(low: r.0, high: r.1, color: c, material: .matte, emission: glow)) }
        /// A rope of gut lying on the ground from place to place, thick and thin by turns.
        mutating func rope(_ p: [(Float, Float)]) { for i in 1..<p.count { let a = p[i - 1], b = p[i], c = i % 2 == 0 ? gut : gutDark; add(min(a.0, b.0), min(a.1, b.1), 0, abs(a.0 - b.0) + 2, abs(a.1 - b.1) + 2, i % 3 == 1 ? 2 : 1, c) } }
    }

    /// One of the sick on its feet. `joints`: belt, neck and lean of the chest; `sway`: how far the chest leans sideways in this frame.
    public static func sick(_ boxes: [Box], joints: SIMD3<Float>, sway: Float, look: Int, skin: UInt32, scale: Float = 1) -> [Box] {
        let w = joints.x, h = joints.y, l = joints.z, mirrored = look % 2 == 1; var c = Carver(boxes, scale: scale, mirrored: mirrored); let sy = mirrored ? -sway : sway, mid = (l / 2).rounded(.towardZero), top = min(w + 8, h), far: Float = 60
        // Everybody has eaten before: mouth, bib and hands are caked.
        c.tint((l + 3)...far, -2...2, h...(h + 2), dried); c.tint((l + 1)...(l + 3), (-2 + sy)...(2 + sy), (w + 4)...far, dried)
        c.tint((l + 6)...far, -far...(-2.9 + sy), (w - 2)...(h + 6), dried); c.tint((l + 6)...far, (2.9 + sy)...far, (w - 2)...(h + 6), dried)
        /// `y`: +1 the near side, -1 the other.
        func side(_ k: Float, _ a: Float, _ b: Float) -> ClosedRange<Float> { k > 0 ? a...b : -b...(-a) }
        func noArm(_ k: Float) { let r = side(k, 2.9 + k * sy, far); c.cut(-far...far, r, (w - 1)...(h + 6)); c.add(l - 1, k > 0 ? 3 + sy : -4 + sy, w + 4, 3, 1, 3, flesh); c.add(l, k > 0 ? 4 + sy : -5 + sy, w + 5, 1, 1, 1, bone); c.tint((l - 3)...(l + 3), side(k, 1 + k * sy, 3.1 + k * sy), (w + 1)...(w + 6), flesh) }
        func boneArm(_ k: Float) { let r = side(k, 2.9 + k * sy, far); c.cut((l + 1)...far, r, (w - 1)...(h + 6)); c.add(l + 1, k > 0 ? 4 + sy : -5 + sy, w + 5, 9, 1, 1, bone); c.add(l + 1, k > 0 ? 3 + sy : -5 + sy, w + 4, 1, 2, 3, flesh)
            for f in 0..<3 { c.add(l + 9, (k > 0 ? 3 : -6) + sy + Float(f) * 1.5, w + 4, 3, 0.8, 1, bone) } }
        func noHands() { for k: Float in [-1, 1] { c.cut((l + 5)...far, side(k, 2.9 + k * sy, far), (w - 2)...(h + 6)); c.add(l + 4, k > 0 ? 3 + sy : -5 + sy, w + 4, 1, 2, 3, flesh); c.add(l + 5, k > 0 ? 4 + sy : -5 + sy, w + 5, 2, 1, 1, bone) } }
        func boneLeg(_ k: Float) { c.tint(-far...far, side(k, 0.9, 3.1), 2...(w - 2), bone); c.cut(-far...far, side(k, 2, 3.2), 2...(w - 3)); c.tint(-far...far, side(k, 0.9, 3.1), (w - 3)...(w - 1), flesh) }
        func belly() { c.cut(mid...far, -2...2, w...(w + 4)); c.add(mid - 1, -2, w, 1, 4, 4, deep); c.tint((mid - 2)...(mid + 2), -3...3, (w + 3)...(w + 5), flesh); c.tint((mid - 2)...(mid + 2), -3...3, (w - 1)...w, flesh)
            c.add(mid, -2, w, 3, 2, 2, gut); c.add(mid + 1, 0, w + 1, 2, 2, 2, gutDark); c.add(mid + 2, -2, w - 5, 1, 2, 6, gut); c.add(mid + 2, 0, w - 3, 2, 1, 4, gutDark); c.add(mid + 2, 1, w - 7, 1, 1, 8, gut) }
        func hole() { c.tint((mid - 3)...(l + 3), -3...3, w...(w + 6), flesh); c.cut(-far...far, -2...2, (w + 1)...(w + 5)); c.add(mid - 1, -1, w, 2, 2, 6, bone); c.add(mid - 1, -2, w - 3, 1, 1, 4, gut); c.add(mid + 1, 1, w - 4, 1, 1, 5, gutDark) }
        func ribs() { let y0 = -3 + sy; c.cut(l...(l + 2.1), y0...(y0 + 6), (w + 2)...top); c.add(l - 1, y0, w + 2, 1, 6, top - w - 2, deep); c.add(l, -1 + sy, w + 3, 1, 2, 2, fresh)
            for z in stride(from: w + 2, to: top, by: 2) { c.add(l + 1, y0, z, 1, 2, 1, bone); c.add(l + 1, y0 + 4, z, 1, 2, 1, bone); c.add(l, y0, z, 1, 1, 1, bone); c.add(l, y0 + 5, z, 1, 1, 1, bone) }
            // The same from behind: the spine lies bare.
            c.tint((l - 3)...(l - 1), (-2 + sy)...(2 + sy), (w + 2)...top, flesh); c.add(l - 3, -0.5 + sy, w + 1, 1, 1, top - w - 1, bone) }
        func flank(_ k: Float) { c.cut(-far...(l + 3), side(k, 1 + k * sy, 3.1 + k * sy), (w + 1)...(top - 1)); c.add(l - 2, k > 0 ? sy : -1 + sy, w + 1, 4, 1, top - w - 2, deep)
            for z in stride(from: w + 2, to: top - 1, by: 2) { c.add(l - 2, k > 0 ? 1 + sy : -3 + sy, z, 1, 2, 1, bone); c.add(l + 1, k > 0 ? 1 + sy : -3 + sy, z, 1, 2, 1, bone); c.add(l - 2, k > 0 ? 2 + sy : -3 + sy, z, 4, 1, 1, bone) }
            c.add(mid, k > 0 ? 2 : -4, w - 6, 2, 2, 7, gut); c.add(mid - 2, k > 0 ? 2 : -3, w - 3, 1, 1, 4, gutDark) }
        func halfHead(_ k: Float) { let y = side(k, k > 0 ? sy : -sy, 5); c.cut(-far...far, y, (h + 2)...(h + 9)); c.add(l, k > 0 ? sy : -2 + sy, h + 2, 4, 2, 1, gut); c.add(l, k > 0 ? sy : -1 + sy, h + 2, 5, 1, 4, flesh); c.tint((l - 2)...far, side(k, k > 0 ? sy : -sy, 4), h...(h + 2), flesh)
            c.add(l + 4, k > 0 ? 1 + sy : -3 + sy, h + 1, 1, 2, 1, bone) }
        func jaw() { c.cut((l + 2)...far, (-3 + sy)...(3 + sy), (h - 1)...(h + 2)); c.add(l + 1, -3 + sy, h, 1, 6, 2, deep); c.add(l + 2, -2 + sy, h + 1, 3, 4, 1, bone); c.add(l + 3, -2 + sy, h - 3, 2, 3, 1, bone); c.add(l + 2, 0 + sy, h - 3, 1, 1, 3, flesh); c.add(l + 3, 0 + sy, h - 1, 2, 1, 1, gut) }
        func skull() { let x = (l + 3.9)...far; c.tint(x, (-3 + sy)...(1 + sy), h...(h + 6), bone); c.tint((l + 1)...(l + 4), (-3.1 + sy)...(-1 + sy), h...(h + 5), bone); for y: Float in [-2, 0.5] { c.add(l + 4.6, y + sy, h + 2, 0.6, 1.5, 2, ink) }; for y: Float in [-3, -1.5, 0] { c.add(l + 4.6, y + sy, h, 0.6, 0.6, 1, ink) }; c.tint(x, (1 + sy)...(3 + sy), h...(h + 4), flesh) }
        func bareChest() { c.tint((l - 3)...(l + 3), (-3.1 + sy)...(0 + sy), (w + 2)...top, skin); c.tint((mid - 3)...(l + 3), (1 + sy)...(3.1 + sy), w...(w + 2), skin) }
        func bitten(_ k: Float) { c.cut(-far...far, side(k, 1.5 + k * sy, 9), (w + 6)...(h + 1)); c.add(l - 2, k > 0 ? 1 + sy : -3 + sy, w + 5, 4, 2, 1, flesh); c.add(l - 1, k > 0 ? 2 + sy : -3 + sy, w + 6, 2, 1, 1, bone) }
        switch look % 8 { case 0: belly(); noArm(1)
        case 1: ribs(); jaw()
        case 2: halfHead(1); boneLeg(-1); bareChest()
        case 3: noHands(); bitten(1); skull()
        case 4: bareChest(); hole()
        case 5: boneArm(1); skull(); belly()
        case 6: flank(1); noArm(1)
        default: boneLeg(1); noArm(-1); jaw(); bareChest() }
        return c.boxes }

    /// Pulls itself along by its arms, dragging its insides. `beat` of 4.
    public static func crawler(look: Int, beat: Int, dress d: Dress, scale: Float = 1) -> [Box] { var c = Carver([], scale: scale, mirrored: look % 2 == 1); let pull: [Float] = [0, 1, 2, 1], b = beat & 3, lift = pull[b] * 0.5
        c.add(-6, -3, 1, 2, 6, 3, flesh); c.add(-7, -2, 1, 1, 1.5, 1.5, bone); c.add(-7, 1, 1, 1, 1.5, 1.5, bone) // where the legs were
        c.add(-4, -3, 0, 5, 6, 4, d.trousers); c.add(-1, -3, 1, 5, 6, 4 + lift, d.coat); c.add(3, -3, 2 + lift, 4, 6, 5, d.coat); c.add(5, -3, 6 + lift, 2, 6, 1, d.skin)
        if look % 3 == 0 { c.cut(-2...4, 0...4, 3...12); c.add(-2, 0, 2, 6, 1, 3, deep); for x: Float in [-2, 0, 2] { c.add(x, 0, 5 + lift, 1, 3, 1, bone); c.add(x, 2, 3, 1, 1, 3, bone) } }
        else if look % 3 == 1 { c.tint(-1...7, -1.5...1.5, 4...12, flesh); c.add(-3, -0.5, 4 + lift, 8, 1, 1.5, bone) }
        let hx: Float = 6, hz = 6 + lift; c.add(hx, -3, hz, 5, 6, 6, d.skin, glow: 40); c.add(hx - 1, -3, hz + 3, 2, 6, 4, d.hair); c.add(hx + 5, -2, hz + 3, 0.6, 1, 2, 0xFF5C38, glow: 210); c.add(hx + 5, 1, hz + 3, 0.6, 1, 2, 0xFF5C38, glow: 210)
        c.add(hx + 4, -2, hz, 1.6, 4, 2, dried); c.add(hx + 5, -1, hz + 0.5, 1, 2, 1, ink)
        if look % 4 == 2 { c.cut((hx - 2)...(hx + 7), 0...4, (hz + 3)...(hz + 9)); c.add(hx, 0, hz + 3, 4, 2, 1, gut) }
        for k: Float in [-1, 1] { let out = k > 0 ? 3 + pull[b] * 2.5 : 8 - pull[b] * 2.5, y = k > 0 ? Float(3) : -5; if look % 4 == 3 && k > 0 { c.add(3, 3, 4 + lift, 2, 1, 2, flesh); c.add(3, 4, 4.5 + lift, 1, 1, 1, bone); continue }
            c.add(3, y, 2 + lift, 3, 2, 4, d.coat); c.add(5, y + k * 0.5, 1, out, 2, 2, d.coat); c.add(5 + out, y + k * 0.5, 0, 3, 2, 1.5, dried) }
        let w: Float = b % 2 == 0 ? 0 : 1; c.rope([(-8, -1), (-11, -1 + w), (-11, 2), (-15, 2 - w)]); c.add(-9, 1, 0, 3, 1, 1, gutDark); return c.boxes }

    /// On its knees with its hands in somebody: digs, tears, chews, digs with the other hand.
    public static func feeding(look: Int, beat: Int, dress d: Dress, scale: Float = 1) -> [Box] { var c = Carver([], scale: scale, mirrored: look % 2 == 1); let b = beat & 3, dip: Float = [3, 0, 1, 3][b]
        for y: Float in [-3, 1] { c.add(-8, y, 0, 8, 2, 2, d.trousers); c.add(-10, y, 0, 3, 2, 2, ink); c.add(-2, y, 1, 3, 2, 5, d.trousers) }
        c.add(-2, -3, 5, 4, 6, 3, d.trousers); c.add(-1, -3, 7, 5, 6, 3, d.coat); c.add(1, -3, 9, 5, 6, 4 - dip / 3, d.coat)
        if look % 3 == 0 { c.tint(-2...7, -1.5...1.5, 7...14, flesh); c.add(-1.6, -0.5, 7, 1, 1, 4, bone); c.add(0, -0.5, 10, 4, 1, 3.6 - dip / 3, bone) } else if look % 3 == 1 { c.cut(-2...4, 1.5...4, 7...11); c.add(-1, 1, 7, 4, 1, 4, deep); for z: Float in [7, 9] { c.add(-1, 2, z, 4, 1, 1, bone) } }
        let hx = 5 + dip * 0.5, hz = 10 - dip; c.add(hx, -3, hz, 5, 6, 6, d.skin, glow: 40); c.add(hx - 1, -3, hz + 3, 2, 6, 4, d.hair); for y: Float in [-2, 1] { c.add(hx + 5, y, hz + 3, 0.6, 1, 2, 0xFF5C38, glow: 210) }
        c.add(hx + 3, -3.1, hz - 0.5, 2.6, 6.2, 2.5, fresh); c.add(hx + 5, -1, hz + 0.5, 1, 2, 1.5, ink)
        for k: Float in [-1, 1] { let digs = b == 0 ? k > 0 : b == 3 ? k < 0 : b == 2, y = k > 0 ? Float(3) : -5; if look % 4 == 2 && k > 0 { c.add(2, 3, 9, 2, 1, 2, flesh); continue }
            c.add(3, y, 8, 3, 2, 4, d.coat); if digs { c.add(5, y, 4, 2, 2, 5, d.coat); c.add(6, y - k, 2, 3, 2, 3, fresh); c.add(8, y - k, 0, 3, 2, 2, fresh) } else { c.add(5, y, 7, 5, 2, 2, d.coat); c.add(9, y - k, 7, 3, 2, 3, fresh) } }
        if b == 1 { c.add(hx + 5, -1, hz - 3, 2, 2, 4, gut); c.add(11, 1, 4, 1, 1, 4, gutDark) } else if b == 2 { c.add(hx + 5, -1, hz, 2, 3, 1, gutDark) }
        return c.boxes }

    /// Somebody on the ground who has been eaten from: `stage` 1 to 4, `look` 0 to 3. The figure lies along +x, head at 7 to 13, `turned` to one side by a texel.
    public static func eaten(_ boxes: [Box], stage: Int, look: Int, turned: Float, dress d: Dress, scale: Float = 1) -> [Box] { guard stage > 0 else { return boxes }
        let mirrored = look % 2 == 1, other = look >= 2; var c = Carver(boxes, scale: scale, mirrored: mirrored); let far: Float = 60, t = mirrored ? -turned : turned
        /// Three pairs of ribs standing up out of an open chest, some broken off.
        func cage(_ low: Float, _ from: Float, _ to: Float, _ height: Float) { var i = 0; for x in stride(from: from, through: to, by: 2) { let broken = (i + look) % 3 == 2; c.add(x, -3, low, 1, 1, height, bone); if !broken { c.add(x, -3, low + height, 1, 2, 1, bone) }; c.add(x, 3, low, 1, 1, broken ? height * 0.5 : height, bone); if !broken || other { c.add(x, 2, low + height, 1, 2, 1, bone) }; i += 1 } }
        func scraps(_ n: Int) { let p: [(Float, Float)] = [(5, 9), (-6, 8), (10, -7), (-2, -10), (-11, 6), (2, 12), (14, 6), (-9, -8)]; for i in 0..<n { let q = p[(i + look * 3) % 8]; c.add(q.0, q.1, 0, i % 2 == 0 ? 2 : 1, i % 3 == 0 ? 2 : 1, 1, i % 4 == 1 ? bone : i % 4 == 3 ? d.coat : flesh) } }
        if stage < 4 {
            // The belly first.
            c.cut(-4...2.5, -2.5...3, 3...far); c.add(-4, -2, 2, 6, 5, 1, deep); c.tint(-5...4, -3.1...4.1, 2...far, flesh); c.add(-3, -2, 3, 3, 2, 1, gut); c.add(0, 0, 3, 2, 3, 1, gutDark); c.add(-2, 1, 3, 2, 1, 2, gut)
            c.rope(other ? [(-1, 3), (-1, 8), (-5, 8), (-5, 11)] : [(0, 3), (0, 7), (4, 7), (4, 10)])
            if stage == 1 { c.cut(11...far, (t - 3.1)...(t), 3...far); c.add(10.5, t - 3, 2, 1.5, 3, 2, flesh); scraps(2) }
            if stage >= 2 { // The chest lies open to the back, and a thigh is down to the bone.
                c.cut(2...7.1, -2.2...3.2, 3...far); c.add(2, -2, 2, 5, 5, 1, deep); c.add(3, -1, 3, 2, 2, 1, fresh); cage(3, 2, 6, 3); c.add(-4, 0, 2.5, 11, 1, 1, bone)
                let k: Float = other ? -1 : 1; c.cut(-9...(-4), k > 0 ? 0...far : -far...0, 1...far); c.add(-9, k > 0 ? 1.5 : -2.5, 1, 6, 1, 1.4, bone); c.add(-10, k > 0 ? 0.5 : -3, 0.5, 2, 2.5, 3, flesh); c.add(-5, k > 0 ? 0.5 : -3, 1, 1, 2.5, 3, flesh)
                c.rope(other ? [(1, -4), (1, -8), (6, -8), (6, -11)] : [(-3, -4), (-3, -8), (-7, -8), (-7, -11)]); c.tint(10...far, (t - 3.1)...(t + 0.5), 3...far, flesh); scraps(4) }
            if stage == 3 { // One arm and half the face have gone the same way.
                let k: Float = other ? 1 : -1; c.cut(-2...far, k > 0 ? 3.9...far : -far...(-3.1), 0.9...far); c.add(3, k > 0 ? 4 : -9, 0, 1, 5, 1, bone); c.add(3, k > 0 ? 8 : -9, 0, 6, 1, 1, bone); c.add(4, k > 0 ? 3 : -4, 1, 2, 1, 3, flesh)
                c.cut(9...far, (t - 3.1)...(t + 3.1), 5...far); c.tint(8...far, (t - 3.1)...(t + 3.1), 3...far, bone); c.add(10, t - 2, 4.5, 1.5, 1.5, 1, ink); c.add(10, t + 0.5, 4.5, 1.5, 1.5, 1, ink); c.add(12, t - 2, 2, 1.2, 4, 1, ink); c.tint(7...9, -4...4, 1...far, flesh); scraps(7) }
            return c.boxes }
        // Bones and rags. What is left of the clothes lies under them.
        let boots = boxes.filter { $0.high.x <= -8.9 * scale && abs($0.low.y) < 6 * scale }, things = boxes.filter { $0.low.x > 11.5 * scale && $0.low.y < -4 * scale || $0.low.y > 5.5 * scale && $0.low.x < -3.5 * scale }; c.boxes = boots; c.tint(-12...far, -far...far, 0...far, d.trousers); c.cut(-far...far, -far...far, 1.6...far); c.boxes += things
        c.add(-5, -4, 0, 5, 4, 1, d.trousers); c.add(0, -5, 0, 5, 5, 1, d.coat); c.add(3, 1, 0, 5, 5, 1, d.coat); c.add(-3, 1, 0, 6, 4, 1, deep); c.add(1, 6, 0, 3, 2, 1, d.coat); c.add(-8, other ? -6 : 5, 0, 3, 3, 1, d.trousers)
        c.add(-5, 0, 1, 12, 1, 1.5, bone); c.add(-6, -3, 1, 2.5, 7, 2, bone); c.add(-5, -1, 1.5, 1, 3, 2, flesh); cage(1, 1, 6, 4) // spine, hips, ribs
        c.add(2, -1.5, 1, 3, 3, 1, flesh)
        c.add(-11, 2, 1, 6, 1, 1, bone); c.add(-12, 1.5, 0.5, 1.5, 2, 2, oldBone); if other { c.add(-9, -9, 0, 1, 6, 1, bone); c.add(-9.5, -10, 0, 2, 2, 1.5, oldBone) } else { c.add(-11, -3, 1, 6, 1, 1, bone); c.add(-12, -3.5, 0.5, 1.5, 2, 2, oldBone) }
        c.add(6, 4, 0, 1, 6, 1, bone); c.add(1, 9, 0, 6, 1, 1, bone); c.add(6, -8, 0, 1, 5, 1, bone); c.add(6, -9, 0, 6, 1, 1, bone); c.add(12, -10, 0, 2, 3, 1, oldBone)
        let y = t + (other ? 2 : -1); c.add(8, y - 2.5, 0.5, 5, 5, 5, bone); c.add(13, y - 2, 0, 1.5, 4, 1.5, oldBone); c.add(12.4, y - 2, 2.5, 1, 1.5, 1.6, ink); c.add(12.4, y + 0.5, 2.5, 1, 1.5, 1.6, ink); c.add(10, y - 1.8, 5, 1.6, 1.4, 0.7, ink); c.add(10, y + 0.5, 5, 1.6, 1.4, 0.7, ink); c.add(8, y - 2.5, 3, 1.5, 5, 2.7, oldBone)
        scraps(8); return c.boxes }
}

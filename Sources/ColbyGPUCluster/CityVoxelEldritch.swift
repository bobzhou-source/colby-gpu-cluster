import Foundation
import simd

/// Procedural voxel models for the two eldritch legends. Like the other
/// fantasy models they face local +X at stamp angle 0 and rest on z = 0.
/// Cthulhu is sculpted at six voxels per world unit (the kaiju density) and
/// stamped at `cthulhuScale`; the Yellow King at 9 voxels per world unit,
/// stamped at `yellowKingScale`.
enum CityVoxelEldritch {
    // MARK: Cthulhu

    static let cthulhuScale: CGFloat = CityScale.kaijuScale

    private static let sea: UInt32 = 0x3C7561
    private static let teal: UInt32 = 0x28544F
    fileprivate static let deep: UInt32 = 0x173E3D
    private static let high: UInt32 = 0x74A791
    private static let ridge: UInt32 = 0x112F2D
    fileprivate static let jade: UInt32 = 0x79A994
    fileprivate static let sucker: UInt32 = 0xBFD9AF
    fileprivate static let seafoam: UInt32 = 0xB6F8DE
    fileprivate static let tipGlow: UInt32 = 0x7FE8C4
    fileprivate static let pupil: UInt32 = 0x183A32
    /// The seafoam organs are emissive; the rest retains a low storm floor.
    private static let skinGlow: UInt8 = 27

    /// Half extent of the torso where it breaks the surface (17 voxels).
    static let cthulhuRadius: CGFloat = 17.0 / 6
    /// Top of the wing claws at full flex (77 voxels; 75 at rest).
    static let cthulhuHeight: CGFloat = 77.0 / 6
    static let tentacleRing: CGFloat = cthulhuRadius + 0.8

    static func cthulhuBodyKey(beat: Int) -> String { "fantasy.cthulhu.body.\(beat & 3)" }

    static func cthulhuTentacleKey(variant: Int, beat: Int) -> String {
        "fantasy.cthulhu.tentacle.\(wrap(variant, 3)).\(beat & 3)"
    }

    static func cthulhuStirringKey(beat: Int) -> String { "fantasy.cthulhu.stirring.\(beat & 1)" }

    /// The breath lifts the head a voxel or two above the hunched shoulders.
    private static func breath(_ beat: Int) -> Int { [0, 1, 2, 1][beat & 3] }

    /// Bulbous mantle, wet pectoral plates, and the bat wings folded
    /// forward enough to show their veins behind the face.
    static func cthulhuBody(beat: Int) -> CityVoxelStack {
        var s = EldritchSculpt()
        let h = breath(beat)
        let flex = [0, 1, 2, 1][beat & 3]
        for side in [-1, 1] { s.batWing(side: side, flex: flex) }

        // Taper at the tide line; the trapezius and deltoids rise out of it.
        s.oval(-4, 0, 4, 13, 17, 23, step: 3, material: .slate, glow: skinGlow) { _, v, w, x, z in
            hide(x, z, v, w, low: true)
        }
        s.oval(-4, 0, 29, 11, 11, 13, step: 3, material: .slate, glow: skinGlow) { _, v, w, x, z in
            hide(x, z, v, w, low: false)
        }
        for side in [-1, 1] {
            s.oval(-4, 12 * side, 24, 11, 7, 11, material: .slate, glow: skinGlow) { _, v, w, x, z in
                hide(x + 2 * side, z, v, w, low: false)
            }
            s.oval(3, 12 * side, 13, 8, 6, 12, step: 3, material: .slate, glow: skinGlow) { _, v, w, x, z in
                hide(x - 3 * side, z, v, w, low: true)
            }
            s.oval(7, 6 * side, 17, 8, 6, 9, material: .slate, glow: skinGlow) { _, v, w, x, z in
                hide(x, z + 2 * side, v, w, low: false)
            }
            s.scutes(center: SIMD3(-4, 12 * side, 24), radii: SIMD3(11, 7, 11), ink: sea, edge: high)
            s.scutes(center: SIMD3(7, 6 * side, 17), radii: SIMD3(8, 6, 9), ink: teal, edge: sea)
        }

        s.oval(-5, 0, 54 + h, 17, 15, 19, material: .slate, glow: skinGlow) { _, v, w, x, z in
            mantle(x, z, v + 0.16 * abs(w))
        }
        // Corrugations follow the skull from the crown down into the brows.
        for lane in -2...2 {
            let outer = abs(lane)
            for z in stride(from: 51 + outer, through: 70 - outer * 3, by: 2) {
                let v = Float(z - 54) / 19
                let y = Float(lane) * (5.3 - 1.7 * max(0, v))
                let w = y / 15
                let u = max(0, 1 - v * v - w * w).squareRoot()
                let x = Int((-5 + 17 * u).rounded())
                let normal = SIMD3(u, w, v)
                s.stack.box(x - 2, Int(y.rounded()) - 1, z + h, 4, 3, 2, outer == 0 ? sea : high,
                            material: .slate, emission: skinGlow, normal: normal)
                s.stack.box(x + 1, Int(y.rounded()) - 1, z + h, 1, 1, 2, sea,
                            material: .slate, emission: skinGlow, normal: normal)
            }
        }
        s.oval(4, 0, 39 + h, 11, 13, 12, material: .slate, glow: skinGlow) { _, v, w, x, z in
            hide(x, z, v, w, low: false)
        }

        // Rear strands wrap the cheeks and fill the silhouette. The longer
        // front strands have independent lengths, curl directions and phase.
        for side in [-1, 1] {
            for (j, length) in [Float(25), 29, 21].enumerated() {
                let y = Float(5 + 3 * j) * Float(side)
                let path = EldritchSculpt.curl(
                    from: SIMD3(Float(9 - j), y, Float(39 + h - j)),
                    length: length, lean: .pi - 0.26, curl: 2.3 + Float(j) * 0.37,
                    yaw: .pi + Float(side) * (0.38 + 0.28 * Float(j)),
                    sway: Float([0, 1, 0, -1][(beat + j + (side > 0 ? 1 : 0)) & 3]) * 2.3,
                    root: 3.8 - Float(j) * 0.4, tip: 0.95
                )
                s.tentacle(path, glowTip: false, jadeFrom: 0.55, tint: 1)
            }
        }
        let beard: [(y: Float, length: Float, yaw: Float)] = [
            (-10.5, 23, -1.15), (-7.3, 33, -0.62), (-3.9, 36, -0.47), (0, 33, 0.58),
            (3.6, 38, 0.22), (7, 30, 0.82), (10.4, 25, 1.12),
        ]
        for (i, strand) in beard.enumerated() {
            let f = Float([0, 1, 0, -1][(beat + i) & 3])
            let path = EldritchSculpt.curl(
                from: SIMD3(14.5 - abs(strand.y) * 0.29, strand.y, 36.5 + Float(h)),
                length: strand.length, lean: .pi - 0.38, curl: 3.4 + Float(i % 3) * 0.43 + f * 0.25,
                yaw: .pi + strand.yaw, sway: f * 2.6, root: 3.1, tip: 0.85
            )
            s.tentacle(path, glowTip: false, jadeFrom: 0.26, tint: i & 1)
        }

        s.stack.box(14, -2, 45 + h, 3, 4, 5, sea, material: .slate, emission: skinGlow, normal: SIMD3(1, 0, 0.4))
        s.stack.box(15, -1, 47 + h, 2, 2, 4, high, material: .slate, emission: skinGlow, normal: SIMD3(0.8, 0, 0.6))
        s.stack.box(14, -3, 40 + h, 3, 6, 2, ridge, material: .slate)

        // Three separated sockets per face flank, flanked by heavy brow
        // scutes. Pale irises, rather than a light sprayed over the hide.
        for side in [-1, 1] {
            s.eye(side: side, x: 16, y: 4, z: 47 + h, width: 5, height: 3)
            s.eye(side: side, x: 14, y: 8, z: 53 + h, width: 4, height: 3)
            s.eye(side: side, x: 13, y: 11, z: 43 + h, width: 4, height: 3)
        }
        return s.stack
    }

    /// The water stem stays planted; the crown rolls through a tight hook
    /// above it, tangential to the tentacle ring rather than toward the shore.
    static func cthulhuTentacle(variant: Int, beat: Int) -> CityVoxelStack {
        var s = EldritchSculpt()
        let v = wrap(variant, 3)
        let b = beat & 3
        let height: Float = [18, 22, 25][v]
        let radius: Float = [4.1, 4.7, 5.2][v]
        let wave: Float = [0, 1, 0, -1][b]
        let root: Float = [3.4, 3.9, 4.4][v]
        var path: [EldritchSculpt.Segment] = []
        for z in stride(from: Float(0), to: height, by: 1.7) {
            let u = z / height
            let p = SIMD3(wave * u * u * 2.1, -u * u * (2 + wave * 0.7), z)
            path.append(.init(p: p, r: root - (root - 2.7) * u, inner: SIMD3(0, 1, 0), t: u * 0.5))
        }
        for i in 0...15 {
            let u = Float(i) / 15
            let a = u * (4.55 + wave * 0.32)
            let round = radius * (1 - 0.22 * u)
            let p = SIMD3(wave * (2.1 + u * 1.7), round * (1 - cos(a)) - 2 - wave * 0.7, height + round * sin(a))
            let inner = SIMD3<Float>(0, cos(a), -sin(a))
            path.append(.init(p: p, r: 2.7 - 1.8 * u, inner: inner, t: 0.5 + 0.5 * u))
        }
        s.tentacle(path, glowTip: true, jadeFrom: 0.16, tint: v & 1)
        return s.stack
    }

    /// The crown of the dome just breaking the water: brow, six seafoam
    /// eyes and a few short tentacle tips. Beat 1 blinks and twitches.
    static func cthulhuStirring(beat: Int) -> CityVoxelStack {
        var s = EldritchSculpt()
        let blink = beat & 1 == 1
        s.oval(-7, 0, -2, 10, 10, 11, glow: skinGlow) { _, v, _, x, z in mantle(x, z, v) }
        s.oval(0, 0, -3, 16, 13, 13, glow: skinGlow) { _, v, _, x, z in mantle(x, z, v) }
        // Brow ridge.
        for side in [-1, 1] {
            for j in 0..<4 {
                let y = side > 0 ? 1 + j * 2 : -3 - j * 2
                s.stack.box(10 - j / 2, y, 8 - (j == 3 ? 1 : 0), 4, 2, 2, j % 2 == 0 ? high : sea,
                            material: .slate, emission: skinGlow, normal: SIMD3(0.4, Float(side) * 0.2, 1))
                s.stack.box(11 - j / 2, y, 7 - (j == 3 ? 1 : 0), 3, 2, 1, ridge, material: .slate)
            }
        }
        for side in [-1, 1] {
            s.eye(side: side, x: 14, y: 4, z: 4, width: 4, height: blink ? 1 : 3)
            s.eye(side: side, x: 11, y: 8, z: 6, width: 3, height: blink ? 1 : 2)
            s.eye(side: side, x: 10, y: 11, z: 2, width: 3, height: blink ? 1 : 2)
        }
        let tips: [(x: Float, y: Float, length: Float, yaw: Float)] = [
            (6, 18, 16, .pi / 2), (-4, -18, 13, -.pi / 2), (15, -12, 10, -.pi / 2),
        ]
        for (i, tip) in tips.enumerated() {
            let twitch: Float = blink ? (i == 1 ? -0.5 : 0.6) : 0
            let path = EldritchSculpt.curl(from: SIMD3(tip.x, tip.y, 0), length: tip.length, lean: -0.2,
                                           curl: 3.6 + twitch, yaw: tip.yaw, sway: 0,
                                           root: 2.4, tip: 0.8)
            s.tentacle(path, glowTip: true, jadeFrom: 0.1, tint: 0)
        }
        return s.stack
    }

    /// Scaly hide: staggered scale marks, highlights toward the light and a
    /// deep tide line near the water.
    private static func hide(_ x: Int, _ z: Int, _ v: Float, _ w: Float, low: Bool) -> UInt32 {
        let row = z / 3
        let tile = (x + 120 + (row & 1) * 2 + Int(w * 3)) / 4
        let mark = (tile * 37 + row * 71 + tile * row) & 31
        if low && z < 5 { return mark < 10 ? ridge : deep }
        if mark < 4 || v < -0.75 { return deep }
        if mark < 9 { return teal }
        if mark >= 28 || (v > 0.5 && mark > 18) { return high }
        return sea
    }

    /// The mantle is smoother than the shoulders: broad teal mottling.
    private static func mantle(_ x: Int, _ z: Int, _ v: Float) -> UInt32 {
        let cell = (x + 64) / 2 * 29 + z / 2 * 53
        let blot = (cell ^ (cell >> 3)) & 31
        if v > 0.9 { return high }
        if blot < 3 { return teal }
        if blot == 31 && v < 0.4 { return ridge }
        return v > 0.5 && blot > 26 ? high : sea
    }

    // MARK: The Yellow King

    static let yellowKingScale: CGFloat = 4
    private static let kingPitch = yellowKingScale / CitySpriteAtlas.groundTexelsPerWorldUnit
    static let yellowKingHeight: CGFloat = 56 * kingPitch
    static let yellowSignLift: CGFloat = yellowKingHeight + 0.65
    static let yellowSignHeight: CGFloat = 21 * kingPitch

    private static let saffron: UInt32 = 0xDDA52E
    private static let shade: UInt32 = 0x88571D
    private static let ochre: UInt32 = 0xB87B27
    private static let umber: UInt32 = 0x542F17
    private static let void: UInt32 = 0x100C15
    private static let paleGold: UInt32 = 0xF7DA88
    private static let ribbonGold: UInt32 = 0xD5B05A
    private static let robeGlow: UInt8 = 50

    static func yellowKingKey(beat: Int) -> String { "fantasy.yellowking.\(beat & 3)" }
    static let yellowSignKey = "fantasy.yellowking.sign"

    static func yellowKing(beat: Int) -> CityVoxelStack {
        var s = CityVoxelStack()
        let b = beat & 3
        let phase = Float(b) * .pi / 2

        // Flat sashes with torn ends. Long tails peel off the back, not
        // radially out of the King's reserved meadow.
        let ribbons: [(y: Float, z: Int, length: Int, gold: UInt32)] = [
            (-5, 36, 23, paleGold), (5, 35, 20, saffron), (-6, 27, 18, saffron),
            (6, 29, 17, ribbonGold), (-5, 20, 14, ochre),
        ]
        for (r, ribbon) in ribbons.enumerated() {
            let side: Float = ribbon.y < 0 ? -1 : 1
            for i in 0..<ribbon.length {
                let t = Float(i) / Float(ribbon.length - 1)
                let wave = sin(t * 8 - phase + Float(r) * 1.7) * t
                let x = -2 - Int((3.4 * t - 1.1 * wave).rounded())
                let y = Int((ribbon.y + side * (3.2 * t + wave)).rounded())
                let z = ribbon.z - i
                let width = t < 0.65 ? 3 : 1
                let ink = i % 6 == 5 ? ochre : ribbon.gold
                let n = SIMD3<Float>(0.55, side * 0.72, wave * 0.24)
                s.box(x, y - width / 2, z, 2, width, 2, ink, emission: robeGlow, normal: n)
                if width == 1 && i < ribbon.length - 2 {
                    s.box(x - 1, y + Int(side), z - 1, 1, 1, 2, ribbon.gold, emission: robeGlow, normal: n)
                }
            }
        }

        // A charcoal-ochre lining beneath deep folds, then a separate
        // embroidered overrobe with a shorter, asymmetric torn hem.
        let tears = [2, 0, 6, 3, 7, 1, 4, 2]
        for z in 0..<39 {
            let t = Float(38 - z) / 38
            let flutter = (z < 9 ? sin(phase + Float(z) * 0.43) : 0) * 0.8
            clothRow(&s, z: z, rx: 3.1 + 3.5 * t * t, ry: 4.3 + 4.6 * t, shift: -Int(max(0, 2 * t + flutter))) { lane, front in
                guard z >= tears[(lane + 24) & 7] + ((b + lane) & 1) else { return nil }
                guard front else { return lane.isMultiple(of: 3) ? umber : shade }
                if abs(lane * 2 + 1) == 1 { return umber }
                return [ochre, shade, saffron, ochre][(lane + 20) & 3]
            }
        }
        for z in 13..<39 {
            let t = Float(38 - z) / 25
            clothRow(&s, z: z, rx: 4.3 + 2.3 * t, ry: 5.7 + 2.4 * t, shift: 0) { lane, front in
                let seam = abs(lane * 2 + 1)
                let end = 13 + tears[(lane + 21) & 7] + (lane > 0 ? 4 : 0)
                guard z >= end, !front || seam > 1 else { return nil }
                if !front { return z <= end + 1 ? ochre : shade }
                if z <= end + 1 || seam == 3 { return paleGold }
                return [saffron, ochre, shade, saffron][(lane + 20) & 3]
            }
        }

        // Broad shoulder cape, shorter scalloped lapels, and deep sleeves.
        for z in 28...38 {
            let t = Float(38 - z) / 10
            clothRow(&s, z: z, rx: 4.7 + 1.8 * t, ry: 5.8 + 2.7 * t, shift: 0) { lane, front in
                let end = 28 + tears[(lane + 25) & 7] / 2
                let seam = abs(lane * 2 + 1)
                guard z >= end, !front || seam >= 3 else { return nil }
                if !front { return shade }
                return z == end || seam == 3 ? paleGold : seam % 4 == 1 ? ochre : saffron
            }
        }
        for side in [-1, 1] {
            for z in 19...34 {
                let t = Float(34 - z) / 15
                let y = side * (5 + Int(t * 2))
                let x = 2 + Int(t * 2)
                let w = t > 0.45 ? 4 : 3
                let n = SIMD3<Float>(0.65, Float(side) * 0.7, 0.1)
                s.box(x, y - 2, z, w, 4, 1, z <= 20 ? shade : saffron, emission: robeGlow, normal: n)
                s.box(x + w - 1, y - 1, z, 1, 2, 1, z <= 21 ? paleGold : ochre,
                      emission: robeGlow, normal: SIMD3(1, 0, 0.2))
            }
            s.box(5, side * 7 - 1, 17, 2, 2, 2, void, normal: SIMD3(1, 0, -0.2))
            s.box(6, side * 7 - 1, 16, 1, 1, 2, paleGold, emission: 52, normal: SIMD3(1, 0, 0))
        }
        s.box(6, -1, 34, 1, 2, 3, paleGold, material: .metal, emission: 94, normal: SIMD3(1, 0, 0.4))
        s.box(7, -1, 35, 1, 2, 1, umber, material: .metal, normal: SIMD3(1, 0, 0))

        // The opening is inset between the hood's thick sides. The dark
        // interior has no eye dots or light sources.
        for z in 36..<52 {
            let t = Float(max(0, z - 44)) / 8
            let shift = Int((3 * t).rounded())
            let ry = 4.8 - 3.5 * t
            let rx = 5.1 - 3.6 * t
            let half = Int(ry.rounded(.up))
            for y in -half..<half {
                let u = (Float(y) + 0.5) / ry
                guard abs(u) < 1 else { continue }
                let v = (1 - u * u).squareRoot()
                let extent = max(1, Int((rx * v).rounded()))
                let aperture = (39...47).contains(z) && abs(y * 2 + 1) < (z >= 46 || z == 39 ? 5 : 7)
                s.box(-shift - extent, y, z, extent * 2 - (aperture ? extent - 1 : 1), 1, 1, shade,
                      emission: robeGlow, normal: SIMD3(-0.4, u, t))
                if aperture {
                    s.box(-shift + 1, y, z, 1, 1, 1, void, normal: SIMD3(1, 0, 0))
                } else {
                    let edge = ((38...48).contains(z) && (abs(y * 2 + 1) == 7 || z == 48 || z == 38))
                    s.box(-shift + extent - 1, y, z, 1, 1, 1, edge ? ribbonGold : saffron,
                          emission: robeGlow, normal: SIMD3(v, u, t))
                }
            }
        }

        // A broken, tilted diadem: one continuous hammered band and
        // staggered, torn metal points rising from its front and rear.
        for y in -5...4 {
            let tilt = (y + 5) / 4
            let x = 2 - abs(y + 1) / 2
            s.box(x - 2, y, 48 + tilt, 3, 1, 2, ochre, material: .metal, emission: 68,
                  normal: SIMD3(0.9, Float(y) * 0.12, 0.3))
            s.box(x, y, 49 + tilt, 1, 1, 1, paleGold, material: .metal, emission: 121,
                  normal: SIMD3(0.8, Float(y) * 0.09, 0.6))
        }
        for (x, y, base, tip) in [(1, -5, 48, 52), (2, -2, 49, 53), (1, 0, 49, 51), (0, 3, 50, 55),
                                  (-3, 2, 50, 53), (-4, -1, 49, 52)] {
            for z in base...tip {
                let n = z - base
                s.box(x - n / 3, y + (y > 0 ? n / 4 : -n / 4), z, 2, n < 2 ? 2 : 1, 1, z == tip ? paleGold : ribbonGold,
                      material: .metal, emission: z == tip ? 141 : 91, normal: SIMD3(0.72, 0.16, 0.7))
            }
        }
        return s
    }

    /// A real standing-relief glyph: three hooked strokes around an off-axis
    /// stem, with umber thickness and hammered gold front edges.
    static func yellowSign() -> CityVoxelStack {
        var s = EldritchSculpt()
        let curves: [[SIMD3<Float>]] = [
            [SIMD3(-1, -8, 2), SIMD3(0, -4, 3), SIMD3(1, -2, 7), SIMD3(2, 1, 10),
             SIMD3(1, 0, 15), SIMD3(0, -3, 19), SIMD3(-1, -7, 18), SIMD3(-1, -9, 15), SIMD3(0, -6, 13)],
            [SIMD3(2, 1, 10), SIMD3(1, 5, 8), SIMD3(0, 9, 11), SIMD3(-1, 9, 15), SIMD3(0, 6, 17)],
            [SIMD3(1, -2, 7), SIMD3(0, 2, 4), SIMD3(-1, 5, 5), SIMD3(0, 8, 2)],
        ]
        for stroke in curves {
            for i in 1..<stroke.count {
                s.raisedLine(stroke[i - 1], stroke[i], size: 3, depth: 4, color: umber,
                             material: .metal, emission: 74, normal: SIMD3(0.7, 0, 0.6))
            }
        }
        for stroke in curves {
            for i in 1..<stroke.count {
                let face = SIMD3<Float>(2, 0, 0)
                s.raisedLine(stroke[i - 1] + face, stroke[i] + face, size: 2, depth: 3,
                             color: i.isMultiple(of: 3) ? 0xF4C14C : paleGold,
                             material: .metal, emission: 207, normal: SIMD3(0.9, 0.15, 0.4))
            }
        }
        return s.stack
    }

    /// One pleated row of cloth. The callback can leave lanes unpainted at
    /// a frayed edge or where a front closure opens over the lining.
    private static func clothRow(_ s: inout CityVoxelStack, z: Int, rx: Float, ry: Float, shift: Int,
                                 tone: (_ lane: Int, _ front: Bool) -> UInt32?) {
        let half = Int(ry.rounded(.up))
        for y in -half..<half {
            let u = (Float(y) + 0.5) / ry
            guard abs(u) < 1 else { continue }
            let v = (1 - u * u).squareRoot()
            let extent = max(1, Int((rx * v).rounded()))
            if let back = tone(y, false) {
                s.box(shift - extent, y, z, extent, 1, 1, back, emission: robeGlow, normal: SIMD3(-v, u, 0.05))
            }
            if let front = tone(y, true) {
                let fold = (y + 20) % 4 == 2 ? 1 : 0
                s.box(shift, y, z, extent + fold, 1, 1, front, emission: robeGlow, normal: SIMD3(v, u, 0.12))
            }
        }
    }

    private static func wrap(_ value: Int, _ modulus: Int) -> Int { ((value % modulus) + modulus) % modulus }
}

/// Horizontal oval chords (a core and two rounded flanks per chord, after
/// the kaiju sculpt) clipped at the waterline, plus tapered curling tubes.
private struct EldritchSculpt {
    var stack = CityVoxelStack()

    struct Segment {
        let p: SIMD3<Float>
        let r: Float
        /// Unit vector toward the centre of the curl: the sucker face.
        let inner: SIMD3<Float>
        let t: Float
    }

    mutating func oval(_ x: Int, _ y: Int, _ z: Int, _ rx: Int, _ ry: Int, _ rz: Int, step: Int = 2,
                       material: CityVoxelMaterial = .matte, glow: UInt8 = 0,
                       tone: (_ u: Float, _ v: Float, _ w: Float, _ x: Int, _ z: Int) -> UInt32) {
        for k in stride(from: -rz, to: rz, by: step) {
            let full = min(step, rz - k)
            var row = z + k
            var height = full
            if row + height <= 0 { continue }
            if row < 0 { height += row; row = 0 }
            let v = (Float(k) + Float(full) * 0.5) / Float(rz)
            let ring = 1 - v * v
            let extent = max(1, Int((Float(rx) * ring.squareRoot()).rounded()))
            for i in stride(from: -extent, to: extent, by: step) {
                let width = min(step, extent - i)
                let u = (Float(i) + Float(width) * 0.5) / Float(rx)
                let t = max(0, ring - u * u).squareRoot()
                let depth = max(1, Int((Float(ry) * t).rounded()))
                let nx = u * Float(ry) / Float(rx), nz = v * Float(ry) / Float(rz)
                let inner = depth * 2 / 3
                if inner > 0 {
                    stack.box(x + i, y - inner, row, width, inner * 2, height, tone(u, v, 0, x + i, row),
                              material: material,
                              emission: glow, normal: SIMD3(nx, 0, nz))
                }
                for sign in [-1, 1] {
                    stack.box(x + i, y + (sign > 0 ? inner : -depth), row, width, depth - inner, height,
                              tone(u, v, Float(sign) * t, x + i, row),
                              material: material, emission: glow, normal: SIMD3(nx, Float(sign) * t, nz))
                }
            }
        }
    }

    /// A tapered path whose heading (from vertical, in the plane turned by
    /// `yaw` about z) bends ever tighter toward the tip. `sway` displaces the
    /// upper length sideways out of the curl plane.
    static func curl(from start: SIMD3<Float>, length: Float, lean: Float, curl: Float, yaw: Float,
                     sway: Float, root: Float, tip: Float) -> [Segment] {
        var segments: [Segment] = []
        var p = start
        var s: Float = 0
        let plane = SIMD2(cos(yaw), sin(yaw))
        let side = SIMD3(-plane.y, plane.x, 0)
        while s <= length {
            let t = s / length
            let r = root + (tip - root) * t
            let theta = lean + curl * pow(t, 2.4)
            let inner = SIMD3(cos(theta) * plane.x, cos(theta) * plane.y, -sin(theta))
            segments.append(Segment(p: p + side * (sway * t * t), r: r, inner: inner, t: t))
            let ds = max(1.2, r * 0.85)
            p += SIMD3(sin(theta) * plane.x, sin(theta) * plane.y, cos(theta)) * ds
            s += ds
        }
        return segments
    }

    /// A cambered wing sail from the shoulder to the claw and four pointed
    /// fingers. The fingers divide broad membranes into scalloped panels.
    mutating func batWing(side: Int, flex: Int) {
        let f = Float(flex), sy = Float(side)
        let root = SIMD2<Float>(8, 23)
        let elbow = SIMD2<Float>(16, 49 + f)
        let wrist = SIMD2<Float>(32 + f * 0.5, 69 + f)
        let claw = SIMD2<Float>(36 + f * 0.5, 74 + f)
        let fingers: [SIMD2<Float>] = [SIMD2(46, 56 + f), SIMD2(42 - f * 0.5, 34), SIMD2(29, 21), SIMD2(16, 23)]
        let outline = [root, elbow, wrist, fingers[0], SIMD2(36, 48), fingers[1], SIMD2(30, 38),
                       fingers[2], SIMD2(20, 29), fingers[3]]
        func inside(_ q: SIMD2<Float>) -> Bool {
            var hit = false
            var b = outline[outline.count - 1]
            for a in outline {
                if (a.y > q.y) != (b.y > q.y), q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { hit.toggle() }
                b = a
            }
            return hit
        }
        func point(_ p: SIMD2<Float>, relief: Float = 0) -> SIMD3<Float> {
            let span = (p.x - 8) / 38
            let x = -9 - (p.y - 23) * 0.11 - 6.6 * span * span + 2.6 * span + relief
            return SIMD3(x, sy * p.x, p.y)
        }

        for z in stride(from: 22, to: 70 + flex, by: 2) {
            for y in stride(from: 8, to: 46, by: 2) {
                let q = SIMD2(Float(y) + 1, Float(z) + 1)
                guard inside(q) else { continue }
                let p = point(q)
                let lane = side > 0 ? y : -y - 2
                let mark = (y * 7 + z * 13 + y * z / 4) & 15
                let near = (Float(z) - 29) / 45 + (Float(y) - 12) / 54
                let hue: UInt32 = near > 0.7 ? (mark < 3 ? 0x547E73 : 0x39665F)
                    : (mark < 7 ? 0x315752 : 0x274641)
                stack.box(Int(p.x.rounded()) - 1, lane, z, 2, 2, 2, hue, emission: 23,
                          normal: SIMD3(0.87, sy * Float(y - 15) * 0.038, 0.2))
            }
        }

        let n = SIMD3<Float>(0.82, sy * 0.41, 0.32)
        for (i, finger) in fingers.enumerated() {
            let anchor = wrist + (finger - wrist) * 0.50
            let branch = anchor + SIMD2(i == 0 ? -1 : -4, -6 - Float(i % 2) * 2)
            let stem = point(wrist, relief: 1)
            let middle = point(anchor, relief: 1.4)
            raisedLine(stem, middle, size: 2, depth: 2, color: 0x729988, material: .slate, emission: 35, normal: n)
            raisedLine(middle, point(finger, relief: 0.8), size: 2, depth: 2, color: 0x507569, material: .slate,
                       emission: 26, normal: n)
            if inside(branch) {
                raisedLine(middle, point(branch, relief: 1), size: 1, depth: 1, color: 0x659085, material: .matte,
                           emission: 24, normal: n)
            }
        }
        raisedLine(point(root, relief: 2), point(elbow, relief: 2), size: 4, depth: 4, color: 0x356259, material: .slate,
                   emission: 29, normal: n)
        raisedLine(point(elbow, relief: 2), point(wrist, relief: 1), size: 3, depth: 3, color: 0x649484, material: .slate,
                   emission: 34, normal: n)
        raisedLine(point(wrist, relief: 1), point(claw, relief: 2), size: 2, depth: 2, color: 0xADC1A0, material: .slate,
                   emission: 38, normal: n)
    }

    /// Local +X is the visible face of the relief.
    mutating func raisedLine(_ a: SIMD3<Float>, _ b: SIMD3<Float>, size: Int, depth: Int, color: UInt32,
                             material: CityVoxelMaterial, emission: UInt8, normal: SIMD3<Float>) {
        let n = max(1, Int(simd_length(b - a).rounded(.up)))
        for i in 0...n {
            let p = a + (b - a) * (Float(i) / Float(n))
            stack.box(Int(p.x.rounded()) - depth / 2, Int(p.y.rounded()) - size / 2, Int(p.z.rounded()) - size / 2,
                      depth, size, size, color,
                      material: material, emission: emission, normal: normal)
        }
    }

    /// Shingled scutes on the camera-side shoulder and pectoral ellipses.
    mutating func scutes(center: SIMD3<Int>, radii: SIMD3<Float>, ink: UInt32, edge: UInt32) {
        for j in -1...2 {
            let z = j * 4
            let v = Float(z) / radii.z
            for i in -1...1 {
                let y = 4 * i + (j.isMultiple(of: 2) ? 0 : 1)
                let w = Float(y) / radii.y
                let t = 1 - v * v - w * w
                guard t > 0.16 else { continue }
                let u = t.squareRoot()
                let x = center.x + Int((radii.x * u).rounded())
                let n = SIMD3(u, w, v + 0.34)
                stack.box(x - 2, center.y + y - 2, center.z + z - 1, 3, 4, 2, ink, material: .slate,
                          emission: 24, normal: n)
                stack.box(x - 1, center.y + y - 1, center.z + z + 1, 2, 2, 1, edge, material: .slate,
                          emission: 26, normal: n)
            }
        }
    }

    mutating func eye(side: Int, x: Int, y: Int, z: Int, width: Int, height: Int) {
        let lane = (side > 0 ? y : -y) - width / 2
        let row = z - height / 2
        let normal = SIMD3<Float>(0.9, Float(side) * 0.28, 0.2)
        stack.box(x - 5, lane - 1, row - 1, 6, width + 2, height + 2, 0x122C29, material: .slate,
                  emission: 16, normal: normal)
        let iris = CityVoxelEldritch.seafoam
        stack.box(x, lane, row, 2, width, height, iris, material: .glass, emission: height == 1 ? 169 : 223, normal: normal)
        if height > 1 {
            stack.box(x + 1, lane + (side > 0 ? 1 : width - 2), row, 1, 1, height - 1, CityVoxelEldritch.pupil,
                      material: .slate, emission: 27, normal: normal)
            stack.box(x + 1, lane + (side > 0 ? 0 : width - 2), row + height - 1, 1, 2, 1, 0xE4FFF0,
                      material: .glass, emission: 249, normal: normal)
        }
        for k in 0..<width + 1 {
            let lift = k >= width / 2 ? 1 : 0
            let j = side > 0 ? k - 1 : width - k
            stack.box(x - 4 - lift, lane + j, row + height + lift, 5, 1, 2, k.isMultiple(of: 3) ? 0x6F9D81 : 0x4A7B65,
                      material: .slate, emission: 30, normal: SIMD3(0.74, Float(side) * 0.3, 0.6))
        }
    }

    /// Hide on the outer face, pale jade along the inner face with sucker
    /// dots, and an optionally luminous seafoam tip.
    mutating func tentacle(_ path: [Segment], glowTip: Bool, jadeFrom: Float, tint: Int) {
        let root: UInt32 = tint == 0 ? 0x366962 : 0x254B47
        let shaft: UInt32 = tint == 0 ? 0x467D69 : 0x32675A
        let tip: UInt32 = tint == 0 ? 0x599784 : 0x528D78
        for (index, seg) in path.enumerated() {
            let r = max(1, Int(seg.r.rounded()))
            let lit = glowTip && seg.t > 0.89
            let base = seg.t < 0.25 ? root : seg.t < 0.7 ? shaft : tip
            let inner = seg.inner
            let pale = seg.t >= jadeFrom
            let cx = Int(seg.p.x.rounded()), cy = Int(seg.p.y.rounded()), cz = Int(seg.p.z.rounded())
            oval(cx, cy, cz, r, r, r, step: r >= 2 ? 2 : 1, material: .slate, glow: lit ? 105 : 27) { u, v, w, x, z in
                if lit { return CityVoxelEldritch.tipGlow }
                let facing = u * inner.x + w * inner.y + v * inner.z
                if pale && facing > 0.42 { return CityVoxelEldritch.jade }
                if facing < -0.35 && (x + z) & 3 == 0 { return CityVoxelEldritch.deep }
                return base
            }
            if pale && !lit && index % 3 == 1 {
                let dot = seg.p + inner * (seg.r + 0.3)
                let across = abs(inner.y) > abs(inner.x)
                stack.box(Int(dot.x.rounded(.down)), Int(dot.y.rounded(.down)), max(0, Int(dot.z.rounded(.down))),
                          across ? 2 : 1, across ? 1 : 2, 1, CityVoxelEldritch.sucker, material: .slate, emission: 40)
            }
        }
    }
}

// MARK: - Abyssal basalt


/// The full horizontal envelope of a basalt spire, including overhangs,
/// is the same footprint used for clearance and for world depth ordering.
struct CityAbyssMonolith: Sendable, Equatable {
    let variant: Int
    let center: CGPoint

    var footprint: CGRect {
        CityAbyssBasalt.shapes[variant].footprint.offsetBy(dx: center.x, dy: center.y)
    }

    var height: CGFloat { CityAbyssBasalt.shapes[variant].height }
    var stackKey: String { CityAbyssBasalt.shapes[variant].key }
}

enum CityAbyssBasalt {
    static let scale: CGFloat = 4
    private static let pitch = scale / CityScale.groundTexelsPerWorldUnit

    struct Shape: Sendable {
        fileprivate struct Stratum: Sendable {
            let x, y, z, depth, height: Int
            let color: UInt32
            let ao: UInt8
        }

        let key: String
        let footprint: CGRect
        let height: CGFloat
        fileprivate let strata: [Stratum]

        func stack() -> CityVoxelStack {
            var stack = CityVoxelStack()
            for seam in strata {
                stack.box(seam.x, seam.y, seam.z, 1, seam.depth, seam.height, seam.color,
                          material: .slate, ao: seam.ao)
            }
            return stack
        }
    }

    static let shapes: [Shape] = [
        make(0, height: 42, radiusX: 8, radiusY: 7, leanX: 9, leanY: -4),
        make(1, height: 30, radiusX: 9, radiusY: 6, leanX: -4, leanY: 6),
        make(2, height: 52, radiusX: 8, radiusY: 7, leanX: -9, leanY: 4),
        make(3, height: 36, radiusX: 7, radiusY: 8, leanX: 5, leanY: 7),
    ]

    private static func make(_ variant: Int, height: Int, radiusX: Int, radiusY: Int,
                             leanX: Int, leanY: Int) -> Shape {
        let shelves: [CGFloat] = [1, 0.89, 0.93, 0.72, 0.77, 0.58, 0.46]
        let colors: [UInt32] = [0x39464A, 0x465254, 0x586365, 0x4B565A, 0x343F45]
        var strata: [Shape.Stratum] = []
        strata.reserveCapacity(96)
        var minX = 0, minY = 0, maxX = 0, maxY = 0, maxZ = 0
        for (level, extent) in shelves.enumerated() {
            let t = CGFloat(level) / CGFloat(shelves.count - 1)
            let cx = Int((CGFloat(leanX) * t).rounded()), cy = Int((CGFloat(leanY) * t).rounded())
            let rx = Int((CGFloat(radiusX) * extent).rounded())
            let ry = Int((CGFloat(radiusY) * extent).rounded())
            let z = level * height / shelves.count
            let thickness = (level + 1) * height / shelves.count - z
            for column in -rx..<rx {
                let x = cx + column
                let chamfer = max(0, abs(column) - rx / 2)
                let seam = (column + 18 + 2 * variant) % 5
                let chip = (column + 23 + level * 3 + variant) % 4 == 0 ? 1 : 0
                let lip = max(1, ry - chamfer - chip)
                let y = cy - lip + (seam == 1 && level > 0 ? 1 : 0)
                let depth = cy + lip - y - (seam == 3 ? 1 : 0)
                guard depth > 0 else { continue }
                let cap = level == shelves.count - 1
                let rise = cap ? max(1, thickness - (leanX > 0 ? rx - column - 1 : rx + column) - chip) : thickness
                let color: UInt32 = level == 0 ? (seam == 1 ? 0x263236 : 0x303C3F)
                    : (cap && seam != 0 ? 0x677273 : colors[seam])
                strata.append(.init(x: x, y: y, z: z, depth: depth, height: rise, color: color,
                                    ao: seam == 0 || level == 0 ? 76 : 26))
                minX = min(minX, x); maxX = max(maxX, x + 1)
                minY = min(minY, y); maxY = max(maxY, y + depth)
                maxZ = max(maxZ, z + rise)
            }
        }
        return Shape(key: "fantasy.rlyeh.basalt.\(variant)",
                     footprint: CGRect(x: CGFloat(minX) * pitch, y: CGFloat(minY) * pitch,
                                       width: CGFloat(maxX - minX) * pitch, height: CGFloat(maxY - minY) * pitch),
                     height: CGFloat(maxZ) * pitch, strata: strata)
    }
}

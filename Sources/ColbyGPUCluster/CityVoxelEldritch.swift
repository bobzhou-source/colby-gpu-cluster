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

    /// Sea-green hide, abyssal shades and seafoam light.
    private static let sea: UInt32 = 0x3E7F6E
    private static let teal: UInt32 = 0x2F6460
    fileprivate static let deep: UInt32 = 0x1F4646
    private static let high: UInt32 = 0x67A88E
    private static let ridge: UInt32 = 0x14352E
    fileprivate static let jade: UInt32 = 0x8CC7A6
    fileprivate static let sucker: UInt32 = 0xCFE8C8
    private static let seafoam: UInt32 = 0x9FFFE0
    fileprivate static let tipGlow: UInt32 = 0x7FE8C4
    private static let pupil: UInt32 = 0x0C2622
    fileprivate static let membrane: UInt32 = 0x1E3A3A
    fileprivate static let membraneLit: UInt32 = 0x24484A
    fileprivate static let rib: UInt32 = 0x3E6E66
    /// Faint self-light so the hide reads in storm darkness.
    private static let skinGlow: UInt8 = 30

    /// Ground half extent of the shoulders at the waterline (17 voxels).
    static let cthulhuRadius: CGFloat = 17.0 / 6
    /// Top of the folded wing claws at the highest breath and wing twitch
    /// (77 voxels; 74 at rest).
    static let cthulhuHeight: CGFloat = 77.0 / 6
    static let tentacleRing: CGFloat = cthulhuRadius + 0.8

    static func cthulhuBodyKey(beat: Int) -> String { "fantasy.cthulhu.body.\(beat & 3)" }

    static func cthulhuTentacleKey(variant: Int, beat: Int) -> String {
        "fantasy.cthulhu.tentacle.\(wrap(variant, 3)).\(beat & 3)"
    }

    static func cthulhuStirringKey(beat: Int) -> String { "fantasy.cthulhu.stirring.\(beat & 1)" }

    /// The breath lifts the head a voxel or two above the hunched shoulders.
    private static func breath(_ beat: Int) -> Int { [0, 1, 2, 1][beat & 3] }

    /// Glowing eye centres of the risen body at its resting breath, in local
    /// voxel coordinates at stamp angle 0.
    static func eyePoints() -> [SIMD3<Float>] {
        let lift = Float(breath(0))
        return [-1, 1].map { side in SIMD3(14, Float(side) * 4.5, 43 + lift) }
    }

    /// Hunched scaly shoulders cut by the waterline at the chest, a tall
    /// ridged octopoid head whose face is a beard of hanging tentacles, and
    /// folded bat wings whose claws clear the crown.
    static func cthulhuBody(beat: Int) -> CityVoxelStack {
        var s = EldritchSculpt()
        let h = breath(beat)
        let twitch = [0, 0, 2, 1][beat & 3]

        // Wings first: the shoulders and head paint over their roots.
        for side in [-1, 1] { s.foldedWing(side: side, lift: h / 2 + twitch, flare: twitch / 2) }

        // Shoulders and upper torso rising out of the water.
        s.oval(-4, 0, 2, 13, 17, 20, glow: skinGlow) { _, v, _, x, z in hide(x, z, v, low: true) }
        for side in [-1, 1] {
            s.oval(-5, 12 * side, 14, 9, 7, 9, glow: skinGlow) { _, v, _, x, z in hide(x, z + side, v, low: true) }
        }

        // Head: the tall mantle leaning back, then the face.
        s.oval(-4, 0, 54 + h, 15, 13, 16, glow: skinGlow) { _, v, _, x, z in mantle(x, z, v) }
        s.oval(3, 0, 38 + h, 11, 13, 12, glow: skinGlow) { _, v, _, x, z in hide(x, z, v, low: false) }

        // Ridged brow overhanging the eyes, notched in the middle.
        for side in [-1, 1] {
            for j in 0..<5 {
                let y = side > 0 ? 1 + j * 2 : -3 - j * 2
                let sag = j >= 3 ? 1 : 0
                s.stack.box(10 - j / 2, y, 47 + h - sag, 4, 2, 2, j % 2 == 0 ? high : sea,
                            material: .slate, emission: skinGlow, normal: SIMD3(0.4, Float(side) * 0.2, 1))
                s.stack.box(11 - j / 2, y, 46 + h - sag, 3, 2, 1, ridge, material: .slate)
            }
        }

        // Seafoam eyes with a dark vertical pupil slit, set under the brow.
        for side in [-1, 1] {
            let y0 = side > 0 ? 2 : -7
            s.stack.box(12, y0 - 1, 40 + h, 2, 7, 6, deep, material: .slate)
            s.stack.box(13, y0 - 1, 41 + h, 1, 7, 4, 0x4FBFA0, material: .glass, emission: 120)
            s.stack.box(13, y0, 41 + h, 2, 5, 4, seafoam, material: .glass, emission: 235)
            s.stack.box(14, y0 + (side > 0 ? 0 : 3), 44 + h, 1, 2, 1, 0xD8FFF2, material: .glass, emission: 255)
            s.stack.box(14, y0 + 2, 41 + h, 1, 1, 4, pupil, material: .glass, emission: 40)
        }

        // The face: a dense beard of nine tentacles hanging over the chest,
        // curling forward and out at the tips.
        let beard: [(y: Float, length: Float, splay: Float)] = [
            (-10, 22, -0.9), (-6.5, 31, -0.5), (-3.2, 37, -0.2), (0, 40, 0),
            (3.2, 36, 0.22), (6.5, 30, 0.52), (10, 23, 0.9),
        ]
        for (i, strand) in beard.enumerated() {
            let sway = Float([0, 1, 0, -1][(beat + i) & 3]) * 1.6
            let path = EldritchSculpt.curl(
                from: SIMD3(13 - abs(strand.y) * 0.25, strand.y, 37 + Float(h)), length: strand.length,
                lean: .pi - 0.12, curl: 2.7 + Float(i % 3) * 0.4, yaw: .pi + strand.splay,
                sway: sway, root: 3.3, tip: 1
            )
            s.tentacle(path, glowTip: false, jadeFrom: 0.6, tint: i % 2 == 0 ? 0 : 1)
        }
        return s.stack
    }

    /// One tentacle rising from the water and curling over at the tip. The
    /// curl turns toward local +Y, across the line of sight of a body facing
    /// the camera.
    static func cthulhuTentacle(variant: Int, beat: Int) -> CityVoxelStack {
        var s = EldritchSculpt()
        let v = wrap(variant, 3)
        let b = beat & 3
        let length: Float = [40, 50, 62][v]
        let curl: Float = [4.4, 5.2, 3.9][v] + [0, 0.3, 0.55, 0.3][b]
        let lean: Float = [-0.22, -0.3, -0.12][v] + [0, 0.07, 0.12, 0.05][b]
        let sway = Float([0, 1, 0, -1][b])
        let path = EldritchSculpt.curl(from: .zero, length: length, lean: lean, curl: curl, yaw: .pi / 2,
                                       sway: sway, root: [3.4, 3.9, 4.4][v], tip: 0.8)
        s.tentacle(path, glowTip: true, jadeFrom: 0.1, tint: 0)
        return s.stack
    }

    /// The crown of the dome just breaking the water: brow, two seafoam eyes
    /// and a few short tentacle tips. Beat 1 blinks and twitches the tips.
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
            let y0 = side > 0 ? 3 : -7
            s.stack.box(11, y0 - 1, 2, 2, 6, 5, deep, material: .slate)
            if blink {
                s.stack.box(12, y0, 4, 2, 4, 1, seafoam, material: .glass, emission: 150)
            } else {
                s.stack.box(12, y0, 3, 2, 4, 3, seafoam, material: .glass, emission: 235)
                s.stack.box(13, y0 + (side > 0 ? 0 : 2), 5, 1, 2, 1, 0xD8FFF2, material: .glass, emission: 255)
                s.stack.box(13, y0 + (side > 0 ? 2 : 1), 3, 1, 1, 3, pupil, material: .glass, emission: 40)
            }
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
    private static func hide(_ x: Int, _ z: Int, _ v: Float, low: Bool) -> UInt32 {
        let tile = (x + 120 + (z / 3 & 1) * 2) / 3
        let mark = (tile * 37 + z / 3 * 71 + tile * (z / 3)) & 31
        if low && z < 5 { return mark < 10 ? ridge : deep }
        if mark < 4 { return deep }
        if mark < 7 { return teal }
        if mark >= 28 || v > 0.72 { return high }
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

    /// Stamped large enough to loom over walkers (about five people tall).
    static let yellowKingScale: CGFloat = 4
    /// 31 voxels tall, crown included, at the stamp scale.
    static let yellowKingHeight: CGFloat = 31.0 / CitySpriteAtlas.groundTexelsPerWorldUnit * yellowKingScale

    private static let saffron: UInt32 = 0xE0A82E
    private static let shade: UInt32 = 0xB07A1C
    private static let ochre: UInt32 = 0xC98F22
    private static let umber: UInt32 = 0x7A5212
    private static let void: UInt32 = 0x0B0A10
    private static let paleGold: UInt32 = 0xF3DC8A
    private static let ribbonGold: UInt32 = 0xF2C443
    private static let robeGlow: UInt8 = 100

    static func yellowKingKey(beat: Int) -> String { "fantasy.yellowking.\(beat & 3)" }

    /// A hovering hooded figure: a ragged robe flaring to a fluttering hem,
    /// a faceless hood under a crooked crown, ribbons streaming behind.
    static func yellowKing(beat: Int) -> CityVoxelStack {
        var s = CityVoxelStack()
        let b = beat & 3
        let phase = Float(b) * .pi / 2

        // Ribbons first so the robe paints over their roots: long sashes
        // trailing down and back from the shoulders, fanning out to either
        // side and rippling with the beat.
        let ribbons: [(y: Float, z: Float, side: Float, length: Int, color: UInt32)] = [
            (-4, 16, -1, 19, ribbonGold), (3, 16, 1, 21, saffron), (-5, 12, -1, 13, saffron), (4, 12, 1, 12, ribbonGold),
        ]
        for (r, ribbon) in ribbons.enumerated() {
            for i in 0..<ribbon.length {
                let t = Float(i)
                let wave = sin(t * 0.6 + phase + Float(r) * 1.9) * min(1.6, 0.2 + t * 0.12)
                let x = Int((-1 - t * 0.45 + wave * 0.5).rounded(.down))
                let y = Int((ribbon.y + ribbon.side * (t * 0.42 + 0.6 * abs(wave))).rounded(.down))
                let z = Int((ribbon.z - t * 0.66).rounded(.down))
                guard z >= 0 else { break }
                let tone = i % 6 == 5 ? shade : ribbon.color
                s.box(x, y, z, 1, 1, 2, tone, emission: 40, normal: SIMD3(0.6, ribbon.side * 0.6, 0.2 * wave))
            }
        }

        // Bell robe: elliptical rows flaring from the shoulders to the hem.
        let hemTop = 6
        for z in hemTop..<18 {
            let t = Float(17 - z) / Float(17 - hemTop) // 0 at the shoulders, 1 at the hem
            let flare = pow(t, 1.5)
            ring(&s, z: z, rx: 2.6 + 3.2 * flare, ry: 3.6 + 3.4 * flare) { y, front in robeTone(y: y, z: z, front: front) }
        }

        // Ragged hem: strips of uneven length around the rim, fluttering back.
        let strips = 18
        for j in 0..<strips {
            let a = Float(j) / Float(strips) * 2 * .pi + 0.1
            let ragged = [4, 2, 5, 3, 1, 4, 2, 6, 2, 3, 1, 4, 5, 2, 3, 2, 4, 1][j]
            let flutter = [0, 1, 0, -1][(b + j) & 3]
            let length = max(1, min(hemTop, ragged + flutter))
            let back = (b + j) % 3 == 0 ? -1 : 0
            let x = Int((cos(a) * 6.2).rounded(.down)), y = Int((sin(a) * 7.4).rounded(.down))
            let facing = cos(a) > 0.2
            let tone = facing ? [ochre, saffron, shade][j % 3] : [shade, umber][j % 2]
            let n = SIMD3(cos(a), sin(a), 0)
            // Two voxels wide along the rim: tatters of cloth, not sticks.
            let across = abs(cos(a)) > abs(sin(a))
            let w = across ? 1 : 2, d = across ? 2 : 1
            s.box(x, y, hemTop - (length + 1) / 2, w, d, (length + 1) / 2 + 1, tone, emission: robeGlow, normal: n)
            s.box(x + back, y, hemTop - length, w, d, length / 2 + 1, tone, emission: robeGlow,
                  normal: n - SIMD3(0, 0, 0.3))
        }

        // A ragged capelet over the shoulders.
        for z in 13..<18 {
            let t = Float(17 - z) / 4
            ring(&s, z: z, rx: 3.0 + 0.9 * t, ry: 4.0 + 1.1 * t) { y, front in
                guard front else { return shade }
                return z == 13 ? ochre : (y + 20) % 3 == 0 ? ochre : saffron
            }
        }
        for (y, x, drop) in [(-5, 1, 2), (-3, 3, 1), (2, 3, 2), (4, 1, 1), (0, 4, 1)] {
            s.box(x, y, 13 - drop, 1, 1, drop, ochre, emission: robeGlow, normal: SIMD3(1, 0, 0))
        }

        // Long sleeves hanging forward, thin pale hands below the cuffs.
        for side in [-1, 1] {
            let lane = side > 0 ? 4 : -6
            s.box(1, lane, 11, 3, 2, 4, saffron, emission: robeGlow, normal: SIMD3(0.7, Float(side) * 0.7, 0))
            s.box(2, lane, 9, 3, 2, 2, ochre, emission: robeGlow, normal: SIMD3(0.8, Float(side) * 0.5, -0.2))
            s.box(2, lane, 8, 3, 2, 1, umber, emission: robeGlow)
            s.box(4, lane + (side > 0 ? 0 : 1), 6, 1, 1, 2, 0xE8DFC4, emission: 20)
        }

        // Deep hood rising to a peak that leans back.
        for z in 17..<27 {
            let top = max(0, z - 21)
            let ry = [3.7, 3.4, 3.0, 2.5, 1.8, 1.2][top]
            let rx = [3.3, 3.1, 2.8, 2.3, 1.7, 1.1][top]
            let lean = [0, 0, 1, 1, 2, 3][top]
            ring(&s, z: z, rx: Float(rx), ry: Float(ry), shift: -lean) { y, front in
                guard front else { return shade }
                return z >= 24 ? ochre : abs(y * 2 + 1) >= 5 ? shade : saffron
            }
        }
        // The faceless opening: a void set into the hood front, under a brim.
        for (z, low, high) in [(18, -2, 1), (19, -2, 1), (20, -2, 1), (21, -2, 1), (22, -1, 0)] {
            s.box(2, low, z, 1, high - low + 1, 1, void)
        }
        s.box(2, -3, 23, 2, 6, 1, shade, emission: robeGlow, normal: SIMD3(0.5, 0, 1))
        s.box(3, -2, 23, 1, 4, 1, ochre, emission: robeGlow, normal: SIMD3(0.8, 0, 0.6))
        // Two faint pale glints in the dark.
        s.box(2, -2, 20, 1, 1, 1, paleGold, emission: 150)
        s.box(2, 1, 20, 1, 1, 1, paleGold, emission: 150)

        // Crooked crown of uneven spikes, tilted to one side atop the hood.
        let crown: [(x: Int, y: Int, h: Int)] = [
            (1, -2, 3), (1, 0, 1), (0, 1, 2), (-2, 2, 4), (-3, 1, 1), (-4, -1, 2), (-3, -3, 1), (-1, -3, 2),
        ]
        for spike in crown {
            let base = 24 + (spike.y > 0 ? 1 : 0) + (spike.y > 1 ? 1 : 0)
            s.box(spike.x, spike.y, base, 1, 1, 1, 0xC9A54A, material: .metal, emission: 90)
            for k in 1..<max(1, spike.h + 1) where spike.h > 1 {
                let drift = k >= 3 ? 1 : 0
                s.box(spike.x, spike.y + drift, base + k, 1, 1, 1, paleGold, material: .metal,
                      emission: k == spike.h ? 150 : 120)
            }
        }
        return s
    }

    /// One elliptical row of cloth: a core chord per lane plus a front and a
    /// back flank with rounded normals.
    private static func ring(_ s: inout CityVoxelStack, z: Int, rx: Float, ry: Float, shift: Int = 0,
                             tone: (_ y: Int, _ front: Bool) -> UInt32) {
        let half = Int(ry.rounded(.down))
        for y in -half..<max(-half + 1, half) {
            let u = (Float(y) + 0.5) / ry
            guard abs(u) < 1 else { continue }
            let t = (1 - u * u).squareRoot()
            let ext = max(1, Int((rx * t).rounded()))
            let core = max(1, ext * 2 / 3)
            let front = tone(y, true)
            s.box(shift - core, y, z, core * 2, 1, 1, front, emission: robeGlow, normal: SIMD3(0, u, 0.2))
            s.box(shift + core, y, z, ext - core, 1, 1, front, emission: robeGlow, normal: SIMD3(t, u, 0.1))
            s.box(shift - ext, y, z, ext - core, 1, 1, tone(y, false), emission: robeGlow, normal: SIMD3(-t, u, 0.1))
        }
    }

    /// Vertical folds of shade in the saffron, a dark seam down the front.
    private static func robeTone(y: Int, z: Int, front: Bool) -> UInt32 {
        guard front else { return shade }
        if y == 0 || y == -1 { return z < 12 ? umber : shade }
        switch (y + 20) % 4 {
        case 0: return shade
        case 2 where z < 9: return ochre
        default: return saffron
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

    /// A folded leathery bat wing behind one shoulder, spread across local Y
    /// so its membrane faces the camera when the body does. The arm climbs to
    /// a clawed wrist above the head; finger ribs fall to a scalloped hem.
    mutating func foldedWing(side: Int, lift: Int, flare: Int) {
        let f = Float(flare), up = Float(lift)
        let root = SIMD2<Float>(10, 20)
        let wrist = SIMD2<Float>(21 + f, 67 + up)
        let claw = SIMD2<Float>(19 + f, 72 + up)
        let fingers: [SIMD2<Float>] = [SIMD2(29 + f, 42 + up / 2), SIMD2(25 + f, 27), SIMD2(16, 26)]
        let notches: [SIMD2<Float>] = [SIMD2(25 + f, 38), SIMD2(19, 30)]
        let outline: [SIMD2<Float>] = [root, wrist, fingers[0], notches[0], fingers[1], notches[1], fingers[2]]
        func inside(_ q: SIMD2<Float>) -> Bool {
            var hit = false
            var j = outline.count - 1
            for i in outline.indices {
                let a = outline[i], b = outline[j]
                if (a.y > q.y) != (b.y > q.y), q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { hit.toggle() }
                j = i
            }
            return hit
        }
        func back(_ y: Float, _ z: Float) -> Int { Int((-9 - (z - 20) * 0.1 - (y - 10) * 0.3).rounded()) }
        let sy = Float(side)
        for z in stride(from: 20, to: 68 + lift, by: 2) {
            for y in stride(from: 10, to: 31 + flare, by: 2) {
                let q = SIMD2(Float(y) + 1, Float(z) + 1)
                guard inside(q) else { continue }
                let lane = side > 0 ? y : -y - 2
                let mark = (y * 7 + z * 13 + (y * z) / 4) & 7
                let tone = mark < 3 ? CityVoxelEldritch.membraneLit : CityVoxelEldritch.membrane
                stack.box(back(q.x, q.y), lane, z, 2, 2, 2, tone, material: .matte, emission: 18,
                          normal: SIMD3(0.85, sy * 0.35, 0.25))
            }
        }
        func bone(_ a: SIMD2<Float>, _ b: SIMD2<Float>, thick: Int) {
            let n = max(1, Int((simd_length(b - a) / 1.5).rounded()))
            for i in 0...n {
                let q = a + (b - a) * (Float(i) / Float(n))
                let y = Int(q.x.rounded()), z = Int(q.y.rounded())
                let lane = side > 0 ? y - thick / 2 : -y - thick / 2
                stack.box(back(q.x, q.y) + 1, lane, z, 2, thick, thick, CityVoxelEldritch.rib, material: .slate,
                          emission: 22,
                          normal: SIMD3(0.8, sy * 0.4, 0.4))
            }
        }
        bone(root, wrist, thick: 3)
        for finger in fingers { bone(wrist, finger, thick: 2) }
        bone(wrist, claw, thick: 2)
    }

    /// Hide on the outer face, pale jade along the inner face with sucker
    /// dots, and an optionally luminous seafoam tip.
    mutating func tentacle(_ path: [Segment], glowTip: Bool, jadeFrom: Float, tint: Int) {
        for (index, seg) in path.enumerated() {
            let r = max(1, Int(seg.r.rounded()))
            let lit = glowTip && seg.t > 0.84
            let tones: [UInt32] = tint == 0 ? [0x34706A, 0x3E7F6E, 0x4E9480] : [0x2F6460, 0x387668, 0x46887A]
            let base = tones[seg.t < 0.25 ? 0 : seg.t < 0.7 ? 1 : 2]
            let inner = seg.inner
            let pale = seg.t >= jadeFrom
            let cx = Int(seg.p.x.rounded()), cy = Int(seg.p.y.rounded()), cz = Int(seg.p.z.rounded())
            oval(cx, cy, cz, r, r, r, step: r >= 2 ? 2 : 1, glow: lit ? 150 : 30) { u, v, w, x, z in
                if lit { return CityVoxelEldritch.tipGlow }
                let facing = u * inner.x + w * inner.y + v * inner.z
                if pale && facing > 0.5 { return CityVoxelEldritch.jade }
                if facing < -0.5 && (x + z) & 3 == 0 { return CityVoxelEldritch.deep }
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

import Foundation

/// Procedural voxel models for the Wave 8 fantasy vignettes. Every model
/// faces local +X at stamp angle 0 and stands on z = 0, like the human rig,
/// so `CityVoxelStack` gives them the same normalized rim ink and lighting.
enum CityVoxelFantasy {
    static let ink: UInt32 = 0x211E30

    // MARK: Alien scout (22 texels)

    static let scoutSkin: UInt32 = 0xA2EE7C
    static let scoutShade: UInt32 = 0x6CC25E
    static let scoutSuit: UInt32 = 0x3F8E9C
    static let scanner: UInt32 = 0x59E8F6

    static func scoutKey(beat: Int, walking: Bool, scanning: Bool) -> String {
        "fantasy.scout.\(walking ? beat & 3 : 0).\(scanning)"
    }

    /// 6 leg + 5 torso + 7 head + 2 stalk + 2 glowing tip = 22 texels.
    static func scout(beat: Int, walking: Bool, scanning: Bool) -> CityVoxelStack {
        var s = CityVoxelStack()
        for y in [-2, 1] {
            let side = y < 0 ? -1 : 1
            let swing = walking ? (beat & 1 == 0 ? side : -side) : 0
            let lift = walking && beat == (side == 1 ? 3 : 1) ? 1 : 0
            s.box(swing - 1, y, lift + 1, 2, 2, 5 - lift, scoutShade)
            s.box(swing - 1, y, lift, 3, 2, 1, 0x2D5562)
        }
        s.box(-2, -2, 6, 4, 5, 5, scoutSuit)
        s.box(-2, -2, 6, 4, 5, 1, 0x2C5D69)
        s.box(1, -1, 7, 1, 3, 1, 0x7FF6FF, emission: 200)
        // Arms: the far one hangs, the near one holds the scanner forward.
        s.box(-1, -4, 7, 2, 2, 4, scoutSkin)
        if scanning {
            s.box(0, 3, 9, 3, 2, 2, scoutSkin)
            s.box(3, 3, 9, 2, 2, 2, 0x2F4F63)
            s.box(5, 3, 10, 1, 2, 1, scanner, emission: 255)
        } else {
            s.box(-1, 3, 7, 2, 2, 4, scoutSkin)
            s.box(1, 3, 7, 2, 2, 1, 0x2F4F63)
            s.box(2, 3, 8, 1, 1, 1, scanner, emission: 230)
        }
        // A big domed head with two dark almond eyes on the +X face.
        // Faintly luminous mint skin keeps its green under the cyan beam.
        s.box(-3, -3, 11, 6, 7, 5, scoutSkin, emission: 46)
        s.box(-2, -2, 16, 4, 5, 2, scoutSkin, emission: 46)
        s.box(-3, -3, 11, 6, 7, 1, scoutShade)
        for y in [-3, 2] {
            s.box(3, y, 13, 1, 2, 2, 0x1A1630)
            s.box(3, y + (y < 0 ? 0 : 1), 15, 1, 1, 1, 0x1A1630)
            s.box(3, y + (y < 0 ? 1 : 0), 14, 1, 1, 1, 0xC8FBFF, emission: 160)
        }
        // Antennae: dark stalks with glowing tips.
        for y in [-2, 2] {
            s.box(0, y, 18, 1, 1, 2, 0x4A9A74)
            s.box(0, y, 20, 1, 1, 2, 0xB8FF9A, emission: 255)
        }
        return s
    }

    // MARK: Shambler (24 texels, exact human parity)

    static let zombieSkin: UInt32 = 0xA9D277
    static let zombieShade: UInt32 = 0x7EA85E
    static let zombieShirt: UInt32 = 0x3F9A98
    static let zombiePants: UInt32 = 0x3B5684

    static func zombieKey(beat: Int, variant: Int) -> String { "fantasy.zombie.\(beat & 3).\(variant & 1)" }

    /// Same 9 leg + 8 torso + 6 head + 1 hair budget as the human rig. A
    /// bob sinks the knees rather than lifting the head, so the silhouette
    /// never exceeds human height.
    static func zombie(beat: Int, variant: Int) -> CityVoxelStack {
        var s = CityVoxelStack()
        let sink = beat & 1
        let waist = 9 - sink
        let shirt: UInt32 = variant & 1 == 0 ? zombieShirt : 0x356F95
        for y in [-3, 1] {
            let side = y < 0 ? -1 : 1
            let swing = beat & 2 == 0 ? side : -side
            let knee = waist / 2 + 1
            s.box(swing - 1, y, knee, 2, 2, waist - knee, zombiePants)
            s.box(swing * 2 - 1, y, 1, 2, 2, knee - 1, zombiePants)
            // A ragged, lighter hem and one bare ankle.
            s.box(swing * 2 - 1, y, knee - 1, 2, 2, 1, 0x5770A0)
            s.box(swing * 2 - 1, y, 1, 2, 2, 1, zombieShade)
            s.box(swing * 2 - 1, y, 0, 3, 2, 1, 0x3A3346)
        }
        s.box(-2, -3, waist - 1, 4, 6, 2, zombiePants)
        s.box(-2, -3, waist, 4, 6, 8, shirt)
        s.box(-2, -3, waist, 4, 6, 1, 0x2C5F64)
        // Tattered shirt: torn hem notches and a skin patch.
        s.box(2, -2, waist, 1, 1, 1, zombieSkin)
        s.box(2, 1, waist + 1, 1, 2, 1, zombieShade)
        s.box(-2, 2, waist + 3, 1, 1, 2, zombieShade)
        // Outstretched arms reach forward along +X at shoulder height.
        let reach = beat & 2 == 0 ? 0 : 1
        for y in [-5, 3] {
            let lead = y < 0 ? reach : 1 - reach
            s.box(-1, y, waist + 5, 3, 2, 2, shirt)
            s.box(2, y, waist + 5, 3 + lead, 2, 2, zombieSkin, emission: 30)
            s.box(5 + lead, y, waist + 5, 1, 2, 1, zombieShade)
        }
        // Head tilts a texel to one side on alternate beats.
        let tilt = beat == 1 ? 1 : beat == 3 ? -1 : 0
        let head = waist + 8
        // A faint moonlit sheen keeps the sage skin green after dark.
        s.box(-2, -3 + tilt, head, 5, 6, 6, zombieSkin, emission: 30)
        s.box(-2, -3 + tilt, head, 5, 6, 1, zombieShade)
        for y in [-2, 1] { s.box(3, y + tilt, head + 3, 1, 1, 1, 0x2A2B3A) }
        s.box(3, -1 + tilt, head + 1, 1, 2, 1, 0x4E5A48)
        s.box(-3, -3 + tilt, head + 5, 5, 6, 1, 0x4B4A3B)
        s.box(-3, -3 + tilt, head + 2, 1, 6, 3, 0x4B4A3B)
        s.box(1, 1 + tilt, head + 6, 2, 2, 1, 0x4B4A3B)
        return s
    }

    // MARK: Meteor and crystal crater

    static let meteorKey = "fantasy.meteor"

    static func meteor() -> CityVoxelStack {
        var s = CityVoxelStack()
        s.box(-4, -4, 0, 8, 8, 8, 0x3C2C48, material: .stone)
        s.box(-3, -5, 1, 6, 10, 6, 0x4A3858, material: .stone)
        s.box(-5, -3, 1, 10, 6, 6, 0x4A3858, material: .stone)
        s.box(1, -2, 5, 4, 4, 4, 0xFFC566, emission: 255)
        s.box(2, -1, 6, 3, 2, 2, 0xFFF4D2, emission: 255)
        s.box(-2, 3, 2, 3, 2, 3, 0xFF8A4C, emission: 230)
        return s
    }

    static let scorchKey = "fantasy.meteor.scorch"

    /// A thin, ragged apron of dark turf, cleanly cut out around the bowl.
    /// Kept separate so its cache does not track the crater's cooling.
    static func scorch() -> CityVoxelStack {
        var s = CityVoxelStack(baseZ: 1)
        let cell = 4
        for x in stride(from: -80, to: 80, by: cell) {
            for y in stride(from: -80, to: 80, by: cell) {
                let cx = x + cell / 2, cy = y + cell / 2
                let r2 = cx * cx + cy * cy
                let grain = ((x / cell * 27) ^ (y / cell * 19)) & 15
                let edge = 70 + grain / 2 + (cx < -15 ? 2 : 0)
                guard r2 >= 48 * 48, r2 < edge * edge else { continue }
                let color: UInt32
                if r2 < 61 * 61 { color = grain < 5 ? 0x413B30 : 0x353429 }
                else if r2 < 69 * 69 { color = grain < 6 ? 0x494938 : 0x3B3D2E }
                else { color = grain < 5 ? 0x535841 : 0x484D38 }
                s.box(x, y, 0, cell, cell, 1, color, material: .foliage)
                if grain.isMultiple(of: 5) {
                    // Flattened straw and char flecks, not standing tufts.
                    s.box(x + 1, y + 1, 0, 2, 1, 1, 0x504738, material: .foliage)
                }
            }
        }
        return s
    }

    static func craterKey(heat: Int) -> String { "fantasy.crater.\(heat)" }

    /// An amethyst and obsidian bowl, with a rim radius of 1.5 world units.
    /// `heat` (0...3) drives the shards' glow as it cools.
    static func crater(heat: Int) -> CityVoxelStack {
        var s = CityVoxelStack()
        let cell = 4
        let rim = 54, slope = 40, pit = 28
        for gx in stride(from: -rim, to: rim, by: cell) {
            for gy in stride(from: -rim, to: rim, by: cell) {
                let cx = gx + cell / 2, cy = gy + cell / 2
                let r = Int((Double(cx * cx + cy * cy)).squareRoot())
                guard r < rim else { continue }
                let n = abs(cx * 31 + cy * 17) % 7
                if r >= slope {
                    let h = r < rim - 6 ? 3 + n % 2 : 1 + n % 2
                    let soil: UInt32 = n % 3 == 0 ? 0x5B4636 : n % 3 == 1 ? 0x4C3B31 : 0x66503B
                    s.box(gx, gy, 0, cell, cell, h, soil, material: .stone)
                    if n == 0 { s.box(gx + 1, gy + 1, h, 2, 2, 1, 0x524839, material: .foliage) }
                } else if r >= pit {
                    s.box(gx, gy, 0, cell, cell, 2, n % 2 == 0 ? 0x2B2236 : 0x342842, material: .stone)
                } else {
                    s.box(gx, gy, 0, cell, cell, 1, n % 3 == 0 ? 0x1C1626 : 0x241C30, material: .glass)
                }
            }
        }
        // Glowing fissures radiate from the strike point across the glass.
        let crack: UInt32 = heat >= 2 ? 0xFFB15C : 0xB27BFF
        let glow = UInt8(min(255, 60 + heat * 65))
        for (dx, dy, length) in [(1, 0, 22), (-1, 0, 18), (0, 1, 20), (0, -1, 24), (1, 1, 14), (-1, -1, 12), (1, -1, 15), (-1, 1, 13)] {
            for step in stride(from: 6, to: length, by: 1) {
                let jog = (step / 5) % 2
                s.box(dx * step + (dy != 0 && dx == 0 ? jog : 0), dy * step + (dx != 0 && dy == 0 ? jog : 0), 1, 1, 1, 1,
                      crack, emission: glow)
            }
        }
        // Crystal shards: a tall amethyst cluster with cyan accents, the
        // central spire a little taller than a person.
        let shards: [(Int, Int, Int, Int, UInt32)] = [
            (0, 0, 30, 4, 0x9A6BE0), (6, -6, 22, 3, 0xB98CFF), (-7, 5, 19, 3, 0x8458CF),
            (8, 7, 15, 3, 0x6FE9F4), (-9, -8, 14, 3, 0xB98CFF), (2, 13, 11, 2, 0x9A6BE0),
            (14, -1, 10, 2, 0x6FE9F4), (-14, 1, 9, 2, 0x8458CF), (-3, -14, 12, 2, 0x6FE9F4),
        ]
        let shine = UInt8(min(255, 90 + heat * 55))
        for (x, y, h, half, color) in shards {
            s.box(x - half, y - half, 1, half * 2, half * 2, h * 2 / 3, color, material: .glass, emission: shine / 2)
            s.box(x - half / 2 - 1, y - half / 2 - 1, 1 + h * 2 / 3, half + 2 - half % 2, half + 2 - half % 2, h / 3 - 1,
                  color, material: .glass, emission: shine)
            s.box(x - half / 2, y - half / 2, h, max(1, half - 1), max(1, half - 1), 1, 0xF1E6FF, material: .glass,
                  emission: shine)
            s.box(x - half, y - half, 2, 1, 1, h / 2, 0xE9D9FF, material: .glass, emission: shine)
        }
        // Settled ejecta in irregular radial spokes. Bake these into the
        // crater stamp so the far pieces depth-sort against the rim and
        // every boulder contributes to the same normalized cast shadow.
        for i in 0..<16 {
            let angle = Double(i) * (.pi / 8) + Double(i % 3 - 1) * 0.095
            let radius = Double(49 + i * 11 % 26)
            let x = Int((cos(angle) * radius).rounded())
            let y = Int((sin(angle) * radius).rounded())
            let width = 6 + i * 3 % 5, depth = 5 + i * 7 % 4
            let height = 4 + i * 5 % 7
            let base: UInt32 = i.isMultiple(of: 3) ? 0x38313E : 0x443D41
            let cap: UInt32 = i.isMultiple(of: 3) ? 0x655B6B : 0x6A5C56
            s.box(x - width / 2, y - depth / 2, 0, width, depth, height - 2, base, material: .stone)
            s.box(x - width / 2 + 1, y - depth / 2 + 1, height - 2,
                  width - 2, depth - 2, 2, cap, material: .stone)
            if height > 6 {
                s.box(x - 1, y, height, 2, 2, 1, cap, material: .stone)
            }
        }
        return s
    }

    // MARK: Woodland fairy ring

    static func fairyKey(lush: Bool) -> String { "fantasy.fairy.\(lush ? "scarlet" : "dormant")" }

    /// Both states occupy the same clearing; it is the fruiting bodies and
    /// moss tufts that shrink when the cluster has no headroom.
    static func fairyRing(lush: Bool) -> CityVoxelStack {
        var s = CityVoxelStack()
        for (i, tuft) in fairyTufts.enumerated() {
            let (x, y, cap, stem) = tuft
            let moss: UInt32 = lush ? (i.isMultiple(of: 3) ? 0x76A447 : 0x4D793F) : 0x6F7546
            s.box(x - 6, y - 5, 0, 12, 10, 2, moss, material: .foliage)
            s.box(x - 4, y - 7, 0, 8, 14, 1, moss, material: .foliage)
            mushroom(&s, x, y, radius: cap, stem: stem, lush: lush)
            let dx = x < 0 ? 6 : -6, dy = i.isMultiple(of: 2) ? 6 : -6
            mushroom(&s, x + dx, y + dy, radius: max(3, cap - 4), stem: stem / 2, lush: lush)
            if lush {
                let ox = x + dx / 2, oy = y - dy
                s.box(ox, oy, 0, 2, 2, 7, 0x446F3B, material: .foliage)
                s.box(ox - 3, oy, 3, 7, 2, 2, 0x78A64D, material: .foliage)
                s.box(ox, oy - 2, 5, 2, 6, 2, 0x97B955, material: .foliage)
            }
        }
        return s
    }

    private static let fairyTufts: [(Int, Int, Int, Int)] = [
        (31, 6, 8, 13), (20, 23, 7, 10), (3, 31, 9, 14), (-15, 26, 6, 7),
        (-27, 16, 8, 11), (-32, -2, 7, 9), (-24, -20, 8, 15), (-9, -28, 6, 9),
        (10, -30, 9, 12), (27, -19, 7, 8)
    ]

    private static func mushroom(_ s: inout CityVoxelStack, _ x: Int, _ y: Int, radius: Int, stem: Int, lush: Bool) {
        let r = lush ? radius : max(2, radius / 2)
        let z = lush ? stem + 1 : max(3, stem / 3 + 1)
        let foot = lush ? 2 : 1
        s.box(x - foot, y - foot, 1, 2 * foot, 2 * foot, z, lush ? 0xE4C397 : 0xA89371)
        let gill: UInt32 = lush ? 0xFFE1AE : 0x98795A
        let edge: UInt32 = lush ? 0xB52D2D : 0x765031
        let crown: UInt32 = lush ? 0xED5138 : 0xA87748
        capBand(&s, x, y, z, r - 1, 1, gill)
        capBand(&s, x, y, z + 1, r, lush && r >= 5 ? 3 : 2, edge)
        let top = z + (lush && r >= 5 ? 4 : 3)
        capBand(&s, x, y, top, r - 1, lush ? 2 : 1, crown)
        guard lush else { return }
        let cream: UInt32 = 0xFFF2CA
        s.box(x - 1, y - 1, top + 2, r >= 6 ? 3 : 1, 2, 1, cream, emission: 18)
        if r >= 5 {
            s.box(x - r + 2, y + 1, top + 2, 2, 2, 1, cream, emission: 18)
            s.box(x + 2, y - r + 1, top + 1, 2, 2, 1, cream, emission: 18)
            s.box(x + 1, y + r - 1, top - 2, 3, 1, 2, cream, emission: 18)
        }
    }

    private static func capBand(_ s: inout CityVoxelStack, _ x: Int, _ y: Int, _ z: Int,
                                _ r: Int, _ height: Int, _ color: UInt32) {
        let bevel = max(1, r / 3)
        s.box(x - r, y - r + bevel, z, r * 2, (r - bevel) * 2, height, color)
        s.box(x - r + bevel, y - r, z, (r - bevel) * 2, r * 2, height, color)
    }

    // MARK: Sky dragon

    // Author in coarse coordinates without making the distant raster
    // sample each horn, rib and wingtip as a fractional pixel.
    static let skySculptDensity = 2
    static let dragonScale: CGFloat = 10 / CGFloat(skySculptDensity)
    static let dragonSwiftScale: CGFloat = 5 / CGFloat(skySculptDensity)
    private static let dragonStroke = [1, 11, 16, 10, 0, -8, -12, -6]

    private struct SkySculpt {
        var stack = CityVoxelStack()

        mutating func box(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32,
                          material: CityVoxelMaterial = .matte, emission: UInt8 = 0) {
            let n = CityVoxelFantasy.skySculptDensity
            stack.box(x * n, y * n, z * n, w * n, d * n, h * n, color, material: material, emission: emission)
        }
    }

    static func dragonWing(phase: Double) -> Int { Int(phase * Double(dragonStroke.count)) & (dragonStroke.count - 1) }

    static func dragonKey(wing: Int) -> String { "fantasy.dragon.\(wing)" }

    private static let dragonTail: [(Int, Int, Int, Int)] = [
        (-10, 0, 11, 6), (-17, -3, 11, 5), (-23, -7, 9, 4), (-29, -8, 7, 4),
        (-35, -6, 7, 3), (-40, -2, 8, 2), (-44, 3, 10, 2), (-47, 9, 13, 1), (-48, 14, 16, 1)
    ]

    // Local span knots: (leading, trailing). The scallops terminate each rib.
    private static let dragonWingEdge = [
        (7, -10), (10, -16), (10, -23), (8, -17), (5, -26),
        (2, -20), (-2, -27), (-7, -21), (-12, -13)
    ]

    static func dragon(wing: Int) -> CityVoxelStack {
        var s = SkySculpt()
        let jade: UInt32 = 0x438D67, deep: UInt32 = 0x245A51, light: UInt32 = 0x6DB889
        let gold: UInt32 = 0xDBA649, bright: UInt32 = 0xF8D486
        let (bones, edge) = (CityVoxelMaterial.metal, CityVoxelMaterial.foliage)

        // The belly describes an S all the way to a forked golden tail fin.
        for i in 1..<dragonTail.count {
            let (ax, ay, az, aw) = dragonTail[i - 1]
            let (bx, by, bz, bw) = dragonTail[i]
            let steps = max(ax - bx, abs(by - ay))
            for j in 0..<steps {
                let x = ax + (bx - ax) * j / steps, y = ay + (by - ay) * j / steps
                let z = az + (bz - az) * j / steps, w = aw + (bw - aw) * j / steps
                s.box(x - 2, y - w, z - w / 2, 3, w * 2, w + 1, jade)
                s.box(x - 2, y - w + 1, z - w / 2 - 1, 3, max(1, w * 2 - 2), 2, gold)
                if j == 1 {
                    s.box(x - 1, y - 1, z + (w + 2) / 2, 2, 2, w > 2 ? 3 : 2, bright, material: bones)
                }
            }
        }
        s.box(-50, 12, 16, 3, 7, 2, light)
        s.box(-51, 14, 17, 3, 5, 3, gold, material: bones)
        s.box(-52, 17, 20, 3, 4, 2, bright)
        s.box(-48, 17, 14, 2, 5, 2, bright)

        s.box(-12, -6, 8, 22, 12, 9, jade)
        s.box(-10, -5, 16, 19, 10, 3, light)
        s.box(-10, -5, 6, 18, 10, 3, gold)
        for x in stride(from: -8, through: 7, by: 5) {
            s.box(x, -5, 6, 1, 10, 2, 0xB6793A)
            s.box(x - 1, -1, 19, 3, 2, 3, bright, material: bones)
        }

        // Rising neck, high cheek ridges, long muzzle and swept-back horns.
        s.box(7, -5, 11, 9, 10, 12, jade)
        s.box(13, -4, 16, 8, 8, 11, light)
        s.box(15, -4, 13, 4, 8, 5, gold)
        s.box(18, -6, 21, 9, 12, 9, jade)
        s.box(21, -5, 28, 7, 10, 3, light)
        s.box(25, -4, 24, 8, 8, 4, jade)
        s.box(29, -3, 24, 5, 6, 3, light)
        s.box(24, -4, 21, 9, 8, 3, deep)
        s.box(25, -3, 20, 8, 6, 2, bright)
        for side in [-1, 1] {
            let cheek = side < 0 ? -7 : 5
            let horn = side < 0 ? -7 : 4
            s.box(19, cheek, 23, 7, 2, 4, deep)
            s.box(23, cheek, 27, 4, 2, 3, ink)
            s.box(24, cheek, 28, 2, 2, 2, 0xFFCE65, emission: 105)
            s.box(21, cheek, 30, 7, 2, 1, light)
            s.box(16, horn, 29, 5, 3, 4, gold, material: bones)
            s.box(13, horn + side, 32, 5, 3, 4, gold, material: bones)
            s.box(11, horn + side * 2, 35, 4, 2, 3, bright, material: bones)
            s.box(10, horn + side * 2, 38, 2, 2, 1, bright)
            s.box(30, side < 0 ? -4 : 3, 26, 2, 1, 2, deep)
            s.box(29, side < 0 ? -4 : 3, 21, 1, 1, 2, 0xFFF1BB)
            let knee = side < 0 ? -9 : 6
            for x in [-8, 8] {
                s.box(x, knee, 5, 5, 3, 7, deep)
                s.box(x - 3, knee, 2, 6, 3, 4, jade)
                s.box(x - 4, knee - 1, 2, 3, 5, 2, bright)
            }
        }

        // Two thin, broad sails with bent spars and scalloped trailing edges.
        let lift = dragonStroke[wing]
        for side in [-1, 1] {
            for span in 3...35 {
                let knot = min((span - 3) / 4, dragonWingEdge.count - 2)
                let t = (span - 3) - knot * 4
                let (l0, r0) = dragonWingEdge[knot], (l1, r1) = dragonWingEdge[knot + 1]
                let lead = l0 + (l1 - l0) * t / 4, trail = r0 + (r1 - r0) * t / 4
                let reach = 3 + (span - 3) * (32 - abs(lift) / 2) / 32
                let y = side < 0 ? -reach - 1 : reach
                let z = 14 + lift * (span - 3) / 32
                let chord = lead - trail + 1, split = trail + chord / 3
                s.box(trail, y, z, chord, 1, 2, 0x438D72, material: edge)
                s.box(split, y, z + 1, lead - split + 1, 1, 1, side < 0 ? 0x72BA8E : 0x85CBA2, material: edge)
                s.box(lead - 1, y, z + 1, 3, 1, 2, gold, material: bones)
                for tip in [13, 21, 29] where span <= tip {
                    let x = lead - (chord - 1) * (span - 3) / (tip - 3)
                    s.box(x, y, z + 2, 2, 1, 1, 0xB2B471)
                }
            }
        }
        return s.stack
    }

    // MARK: White swifts riding the dragon's wake

    static func dragonSwiftKey(beat: Int) -> String { "fantasy.dragon.swift.\(beat)" }

    static func dragonSwift(beat: Int) -> CityVoxelStack {
        var s = SkySculpt()
        let white: UInt32 = 0xFFFAE8, feather: UInt32 = 0xD5E3DB
        s.box(-4, -1, 2, 7, 3, 3, white)
        s.box(2, -1, 4, 3, 3, 2, white)
        s.box(5, 0, 4, 2, 1, 1, 0xDBAA63)
        s.box(4, -1, 5, 1, 1, 1, ink)
        let lift = [2, 0, -2, -1][beat]
        for side in [-1, 1] {
            s.box(-7, side < 0 ? -2 : 1, 2, 4, 1, 1, feather)
            for i in 0..<4 {
                let y = side < 0 ? -2 - (i + 1) * 2 : 2 + i * 2
                s.box(-i - 2, y, 3 + lift * i / 3, 5 - i, 2, 2, i == 3 ? 0x81939A : feather)
            }
        }
        return s.stack
    }

    // MARK: Perched songbird

    static func birdKey(beat: Int) -> String { "fantasy.bird.\(beat & 1)" }

    static func bird(beat: Int) -> CityVoxelStack {
        var s = CityVoxelStack()
        let peck = beat & 1
        s.box(-2, -1, 1, 4, 3, 3, 0x5E86C2)
        s.box(-1, -1, 1, 3, 3, 1, 0xF2B66D)
        s.box(-3, 0, 2, 1, 1, 1, 0x3C5B8E)
        s.box(1, -1, 3 - peck, 2, 3, 2, 0x5E86C2)
        s.box(3, 0, 3 - peck, 1, 1, 1, 0xF7C548)
        s.box(2, -1, 4 - peck, 1, 1, 1, ink)
        s.box(-1, 0, 0, 1, 1, 1, 0x8A6A3A)
        return s
    }
}

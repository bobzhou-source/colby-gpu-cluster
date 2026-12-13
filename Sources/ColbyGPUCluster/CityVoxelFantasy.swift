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

    static func craterKey(heat: Int) -> String { "fantasy.crater.\(heat)" }

    /// A smoking amethyst and obsidian bowl, about 1.6 world units across
    /// the rim. `heat` (0...3) drives the shards' glow as it cools.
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
                    if n == 0 { s.box(gx + 1, gy + 1, h, 2, 2, 1, 0x7A9A55, material: .foliage) }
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
        // Obsidian chunks thrown onto the rim.
        for (x, y) in [(-46, 8), (40, -22), (18, 44), (-26, -42), (44, 26)] {
            s.box(x - 3, y - 2, 2, 6, 5, 4, 0x221B2C, material: .glass)
            s.box(x - 1, y - 1, 6, 3, 3, 2, 0x3A2D4C, material: .glass, emission: heat > 1 ? 70 : 0)
        }
        return s
    }

    // MARK: Woodland fairy ring

    static func fairyKey(glow: Int) -> String { "fantasy.fairy.\(glow)" }

    /// A mossy ring of red-cap and amethyst mushrooms. `glow` 0...3 lights
    /// the amethyst caps and emerald-cyan gills at night.
    static func fairyRing(glow: Int) -> CityVoxelStack {
        var s = CityVoxelStack()
        let radius = 34.0
        let count = 12
        for i in 0..<(count * 2) {
            let a = Double(i) / Double(count * 2) * 2 * .pi
            let x = Int((cos(a) * radius).rounded()), y = Int((sin(a) * radius).rounded())
            s.box(x - 4, y - 4, 0, 8, 8, 1, i % 3 == 0 ? 0x5E8A4A : 0x6E9A52, material: .foliage)
        }
        let light = UInt8(glow * 80)
        for i in 0..<count {
            let a = Double(i) / Double(count) * 2 * .pi + 0.13
            let wobble = Double((i * 7) % 5 - 2)
            let x = Int((cos(a) * (radius + wobble)).rounded()), y = Int((sin(a) * (radius + wobble)).rounded())
            let red = i % 2 == 0
            let tall = 3 + (i * 5) % 3
            let wide = red ? 3 : 2
            s.box(x - 1, y - 1, 1, 2, 2, tall, 0xEDE1CC)
            let cap: UInt32 = red ? 0xD8423A : 0x9A6BE0
            s.box(x - wide, y - wide, 1 + tall, wide * 2, wide * 2, 2, cap, emission: red ? 0 : light)
            s.box(x - wide + 1, y - wide + 1, 3 + tall, wide * 2 - 2, wide * 2 - 2, 1, cap, emission: red ? 0 : light)
            if red {
                s.box(x - 2, y, 3 + tall, 1, 1, 1, 0xFFF3E0)
                s.box(x + 1, y - 2, 2 + tall, 1, 1, 1, 0xFFF3E0)
            }
            if glow > 0 {
                s.box(x - wide, y - wide, tall, wide * 2, wide * 2, 1, 0x6FF5C8, emission: light)
            }
        }
        return s
    }

    // MARK: Sky dragon (authored coarse, stamped at `dragonScale`)

    /// About five world units nose to tail: small beside the kaiju, but a
    /// readable silhouette at its glide altitude.
    static let dragonScale: CGFloat = 4

    static func dragonKey(wing: Int) -> String { "fantasy.dragon.\(wing & 3)" }

    static func dragon(wing: Int) -> CityVoxelStack {
        var s = CityVoxelStack()
        let jade: UInt32 = 0x3FA37A, deep: UInt32 = 0x2C7A5C, gold: UInt32 = 0xE8B84A
        // Tail tapers back along -X, curling slightly.
        for i in 0..<6 {
            let x = -8 - i * 3, w = max(1, 3 - i / 2)
            s.box(x - 3, -w / 2 + (i > 3 ? 1 : 0), 4 - i / 3, 3, w, w, i.isMultiple(of: 2) ? jade : deep)
        }
        s.box(-28, 0, 3, 3, 1, 3, gold)
        // Torso, gold belly plates, dorsal ridge.
        s.box(-8, -2, 3, 14, 5, 5, jade)
        s.box(-7, -2, 2, 12, 5, 1, gold)
        for x in stride(from: -6, to: 6, by: 3) { s.box(x, 0, 8, 2, 1, 1, gold) }
        // Neck rises to a horned head with a jade snout.
        s.box(5, -1, 6, 4, 3, 4, jade)
        s.box(8, -2, 8, 6, 5, 4, jade)
        s.box(14, -1, 8, 3, 3, 2, deep)
        s.box(12, -2, 11, 1, 1, 1, ink)
        s.box(12, 2, 11, 1, 1, 1, ink)
        s.box(9, -2, 12, 1, 1, 3, gold)
        s.box(9, 2, 12, 1, 1, 3, gold)
        s.box(15, -2, 9, 1, 1, 2, 0xF2E3B0)
        // Claws tucked under the belly.
        s.box(-4, -2, 1, 2, 1, 1, gold)
        s.box(2, 2, 1, 2, 1, 1, gold)
        // Wings: membranes span local Y, the stroke raises or lowers the tips.
        let lift = [6, 2, -4, 2][wing & 3]
        for side in [-1, 1] {
            for seg in 0..<4 {
                let y0 = side < 0 ? -3 - (seg + 1) * 4 : 3 + seg * 4
                let z = 7 + lift * (seg + 1) / 4
                let chord = 8 - seg * 2
                s.box(-4, y0, z, chord, 4, 1, seg == 3 ? 0x7FDDB0 : 0x5CC79A)
                s.box(-4 + chord - 1, y0, z, 1, 4, 1, gold)
            }
        }
        return s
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

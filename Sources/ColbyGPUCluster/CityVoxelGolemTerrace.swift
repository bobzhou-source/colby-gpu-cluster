import CoreGraphics

/// The guardian's low stone dais and the props planted into its top plane.
/// Positions are world offsets from the same pivot used by the guardian.
enum CityVoxelGolemTerrace {
    static let deckScale: CGFloat = 4
    static let deckZ = CityScale.world(4) * deckScale
    static let runestoneScale: CGFloat = 3.4
    static let flowerScale: CGFloat = 2.7
    static let shardScale: CGFloat = 2.6
    static let riseStages = 6

    static let stones = [
        CGPoint(x: -13.0, y: 3.0), CGPoint(x: -9.8, y: 10.0),
        CGPoint(x: -1.4, y: 11.9), CGPoint(x: 8.1, y: 10.1), CGPoint(x: 13.2, y: 3.5),
    ]
    static let beds = [
        CGPoint(x: -12.6, y: -2.6), CGPoint(x: -11.2, y: 6.3), CGPoint(x: -8.0, y: 10.6),
        CGPoint(x: -5.0, y: 11.7), CGPoint(x: 1.2, y: 11.3), CGPoint(x: 4.3, y: 11.5),
        CGPoint(x: 8.9, y: 9.9), CGPoint(x: 11.3, y: 6.9), CGPoint(x: 13.1, y: 0.8),
    ]
    private static let stoneHeights = [43, 39, 47, 42, 45]
    private static let cuts: [[UInt8]] = [
        [0b00100, 0b01110, 0b10101, 0b00100, 0b00100],
        [0b01010, 0b01010, 0b01110, 0b00100, 0b01110],
        [0b00100, 0b01010, 0b10001, 0b01010, 0b00100],
        [0b01100, 0b00110, 0b01100, 0b00110, 0b00100],
        [0b10001, 0b01010, 0b00100, 0b01010, 0b10001],
    ]

    static func exposedHeight(stone: Int, stage: Int) -> Int {
        stoneHeights[stone] * stage / riseStages
    }

    /// Stagger the rise of neighboring stones. An inactive or just-triggered
    /// defense has no geometry, and a settled defense shares fixed cache keys.
    static func stage(stone: Int, rise: Double) -> Int {
        let u = min(1, max(0, (rise - Double(stone) * 0.055) / 0.70))
        return Int((1 - (1 - u) * (1 - u)) * Double(riseStages))
    }

    static func runestone(stone: Int, stage: Int) -> CityVoxelStack {
        let height = stoneHeights[stone]
        let buried = height - exposedHeight(stone: stone, stage: stage)
        var s = CityVoxelStack()
        // Clip each slice against the terrace before lighting and shadowing.
        // The buried part cannot flash over the paving or cast a long shadow.
        func slice(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32,
                   material: CityVoxelMaterial = .stone, emission: UInt8 = 0) {
            let base = max(z, buried)
            s.box(x, y, base - buried, w, d, z + h - base, color, material: material, emission: emission)
        }
        let lean = stone % 3 - 1
        let side: UInt32 = stone.isMultiple(of: 2) ? 0x777D84 : 0x7D787F
        slice(-15, -10, 0, 31, 21, 7, 0x666C74)
        slice(-17, -8, 3, 32, 17, 5, 0x82838C)
        slice(-15, -9, 7, 30, 15, height - 14, side)
        slice(-13 + lean, -8, height - 10, 28, 17, 6, 0x95979D)
        slice(-11 + 2 * lean, -7, height - 6, 23, 14, 5, 0xA4A29F)
        slice(-8 + 2 * lean, -5, height - 2, 16, 11, 2, 0xA9A9A2)
        // The front is dressed stone except where a cut exposes the inset
        // mineral. Each 5x5 cell is either face stone or an actual recess.
        slice(-15, 6, 7, 30, 3, 6, 0x91939A)
        slice(-15, 6, 13, 3, 3, 23, 0x85888E)
        slice(13, 6, 13, 2, 3, 23, 0x777C85)
        slice(-12, 6, 33, 25, 3, 3, 0x92969A)
        let pattern = cuts[stone]
        for row in 0..<5 {
            for col in 0..<5 {
                let x = -12 + 5 * col, z = 13 + 4 * (4 - row)
                if pattern[row] & (1 << col) != 0 {
                    slice(x, 6, z, 5, 1, 4, 0x4E645D)
                    slice(x, 7, z + 1, 5, 1, 3, stone.isMultiple(of: 2) ? 0xA9D6A2 : 0x97C9B3, emission: 115)
                } else {
                    let tone: UInt32 = (row + col + stone).isMultiple(of: 4) ? 0x8A8C91 : 0x858990
                    slice(x, 6, z, 5, 3, 4, tone)
                }
            }
        }
        // Broad moss pads on the shoulders and a ragged tongue down one side.
        let mossX = -10 + (stone % 3) * 3
        slice(mossX, -5, height - 3, 14, 12, 3, 0x698856, material: .foliage)
        slice(mossX + 3, -4, height - 2, 11, 8, 2, 0x86A265, material: .foliage)
        slice(-17, -6 + stone % 3, height - 13, 5, 10, 6, 0x5C7852, material: .foliage)
        slice(-16, -4, 7, 4, 8, 5, 0x6F8555, material: .foliage)
        return s
    }

    static func deck() -> CityVoxelStack {
        var s = CityVoxelStack()
        let cuts = [32, 13, 5, 0, 0, 5, 13, 32]
        for (row, cut) in cuts.enumerated() {
            let edge = 135 - cut, y = -120 + row * 30
            s.box(-edge, y, 0, edge * 2, 30, 2, 0x555865, material: .stone)
            let first = -edge + 1
            var x = first
            while x < edge - 2 {
                let w = min(edge - x - 1, 16 + abs(x * 7 + row * 19) % 19)
                let hash = abs(x * 31 + row * 17)
                let tone = UInt32(0x797E80 + 0x030303 * (hash % 7))
                let exposed = row == 0 || row == 7 || x == first || x + w + 2 >= edge
                s.box(x, y + 1, 2, w, 28, 2, tone, material: .stone)
                if exposed, hash % 4 < 2 {
                    s.box(x + w / 4, y + 4 + hash % 12, 3, max(3, w / 2), 9, 1,
                          hash.isMultiple(of: 2) ? 0x74835D : 0x667A59, material: .foliage)
                }
                x += w + 2
            }
        }
        return s
    }

    static func flowers(variant: Int, stage: Int) -> CityVoxelStack {
        let petals: UInt32 = switch variant {
        case 0: 0xEAB04F
        case 1: 0xD97CAB
        default: 0xEDE1B7
        }
        var s = CityVoxelStack()
        for (index, offset) in [(-8, -3), (0, 4), (8, -5)].enumerated() {
            let (x, y) = offset
            let z = 5 + (index * 7 + variant * 4) % 8 + stage
            s.box(x - 1, y - 1, 0, 3, 3, z, 0x557E4D, material: .foliage)
            s.box(x - 4, y - 2, 4, 7, 4, 2, 0x719357, material: .foliage)
            s.box(x - 3, y - 3, z, 6, 6, 3, petals, emission: 22)
            if stage > 0 {
                let spread = 5 + stage
                s.box(x - spread, y - 3, z + 1, spread * 2, 6, 2, petals, emission: 22)
                s.box(x - 3, y - spread, z + 1, 6, spread * 2, 2, petals, emission: 22)
                s.box(x - 2, y - 2, z + 2, 4, 4, 2, 0xF9D578, emission: 50)
            }
        }
        return s
    }

    static func shard(variant: Int) -> CityVoxelStack {
        let notch = variant * 2
        var s = CityVoxelStack()
        s.box(-3, -3, 0, 7, 6, 2, 0x535B66, material: .stone)
        s.box(-7, -4, 2, 14, 9, 5 + notch, 0x8C9196, material: .stone)
        s.box(-5 + notch, -4, 7 + notch, 10, 8, 3, 0xA1A19F, material: .stone)
        s.box(-6 + notch, -3, 8 + notch, 8, 7, 3, 0x759359, material: .foliage)
        s.box(-7 + notch, -1, 5 + notch, 4, 6, 4, 0x577451, material: .foliage)
        return s
    }
}

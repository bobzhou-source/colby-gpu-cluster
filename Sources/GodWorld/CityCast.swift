import VoxelEngine

/// Authored once in city texels; the city stamps the blocks into a stack and the crowd into a pose.
public enum CityCast {
    public static let ink: UInt32 = 0x211E30, leather: UInt32 = 0x79432E, gold: UInt32 = 0xFFBA35, cream: UInt32 = 0xFFF0D1
    /// Three overlapping blocks from hip to shoe. Keep the order for ties at the knee.
    public static func leg(y: Int, waist: Int, sole: Int, shin: Int, knee: Int, kneeX: Int, seated: Bool, pants: UInt32, shoe: UInt32, material: VoxelEngine.Material = .matte) -> (Box, Box, Box) {
        let hipX = -1
        return (Box(seated ? -2 : min(hipX, kneeX), y, knee, seated ? shin + 4 : 2 + abs(hipX - kneeX), 2, waist - knee + (seated ? 1 : 0), pants, material),
                Box(seated ? shin : min(shin, kneeX), y, sole + 1, seated ? 2 : 2 + abs(kneeX - shin), 2, knee - sole - 1, pants, material),
                Box(shin, y, sole, 3, 2, 1, shoe))
    }

    static func step(_ boxes: inout [Box], y: Float, waist: Float, swing: Float, lift: Float, pants: UInt32, shoe: UInt32, material: VoxelEngine.Material = .matte) {
        let z = Int(waist), sole = Int(lift), x = Int(swing)
        let (thigh, calf, boot) = leg(y: Int(y), waist: z, sole: sole, shin: x - 1, knee: (z + sole + 1) / 2,
            kneeX: x / 2 + sole / 2 - 1, seated: false, pants: pants, shoe: shoe, material: material)
        boxes.append(thigh); boxes.append(calf); boxes.append(boot)
    }

    public static func face(x: Int, y: Int = 0, z: Int, skin: UInt32, material: VoxelEngine.Material = .matte, glow: UInt8 = 0) -> Box {
        Box(x - 2, y - 3, z, 5, 6, 6, skin, material, glow: glow)
    }
    public static func eyes(x: Int, y: Int = 0, z: Int, height: Int = 1, color: UInt32 = ink, glow: UInt8 = 0) -> (Box, Box) {
        (Box(x + 2, y - 2, z + 2, 1, 1, height, color, glow: glow), Box(x + 2, y + 1, z + 2, 1, 1, height, color, glow: glow))
    }

    public static let woodBirdScale = 0.8
    public static func woodBird(beat: Int) -> [Box] {
        let rise = beat == 0 ? 3 : beat == 2 ? -2 : 0
        var bird: [Box] = [.init(-3, -1, 1, 7, 2, 2, 0x535D6C), .init(1, -1, 2, 3, 2, 2, 0x9D9F96), .init(-6, -1, 2, 3, 2, 1, 0x555A65)]
        for side in [-1, 1] {
            bird.append(.init(-2, side < 0 ? -4 : 1, 2, 4, 3, 2, 0x787D80))
            bird.append(.init(-3, side < 0 ? -8 : 4, 2 + rise, 4, 4, 2, 0x4C5969))
        }
        return bird
    }
    public static func butterfly(_ index: Int) -> UInt32 { index.isMultiple(of: 2) ? 0xFFBF5C : 0x86DDEC }
    public static func spark(_ color: UInt32, glow: UInt8) -> Box { .init(-1, -1, -1, 2, 2, 2, color, .glass, glow: glow) }
  private static let scoutSkin: UInt32 = 0xA2EE7C, scoutShade: UInt32 = 0x6CC25E, scoutSuit: UInt32 = 0x3F8E9C, scanner: UInt32 = 0x59E8F6
  private static let scoutTorso: [Box] = [
    .init(-2, -2, 6, 4, 5, 5, scoutSuit, .metal), .init(-2, -2, 6, 4, 5, 1, 0x2C5D69, .metal),
    .init(-3, -1, 7, 1, 3, 3, 0x294A60, .metal), .init(-3, -1, 9, 1, 3, 1, scanner, .glass, glow: 105),
    .init(-2, -2, 10, 4, 5, 1, 0xA4D7C9, .metal), .init(1, -1, 7, 1, 3, 1, 0x7FF6FF, .glass, glow: 200),
    .init(-1, -4, 7, 2, 2, 4, scoutSkin), .init(-1, -4, 8, 2, 2, 1, 0x306579, .metal)]
  private static let scannerRaised: [Box] = [.init(0, 3, 9, 3, 2, 2, scoutSkin), .init(3, 3, 9, 2, 2, 2, 0x2F4F63), .init(5, 3, 10, 1, 2, 1, scanner, glow: 255)]
  private static let scannerLowered: [Box] = [.init(-1, 3, 7, 2, 2, 4, scoutSkin), .init(1, 3, 7, 2, 2, 1, 0x2F4F63), .init(2, 3, 8, 1, 1, 1, scanner, glow: 230)]
  private static let scoutHead: [Box] = [
    .init(-2, -2, 11, 5, 5, 2, scoutShade), .init(-3, -2, 12, 6, 5, 4, scoutSkin, glow: 46),
    .init(-2, -3, 12, 5, 7, 4, scoutSkin, glow: 46), .init(-2, -2, 16, 4, 5, 2, 0xC1FA91, glow: 46),
    .init(-2, -3, 12, 4, 7, 1, scoutShade), .init(3, 0, 12, 1, 1, 1, 0x376456),
    .init(3, -3, 13, 1, 2, 2, 0x1A1630), .init(3, -3, 15, 1, 1, 1, 0x1A1630), .init(3, -2, 14, 1, 1, 1, 0xC8FBFF, glow: 160),
    .init(3, 2, 13, 1, 2, 2, 0x1A1630), .init(3, 3, 15, 1, 1, 1, 0x1A1630), .init(3, 2, 14, 1, 1, 1, 0xC8FBFF, glow: 160),
    .init(0, -2, 18, 1, 1, 2, 0x4A9A74), .init(0, -2, 20, 1, 1, 2, 0xB8FF9A, glow: 255), .init(0, 2, 18, 1, 1, 2, 0x4A9A74), .init(0, 2, 20, 1, 1, 2, 0xB8FF9A, glow: 255)]
    public static func scout(beat: Int, walking: Bool, scanning: Bool) -> [Box] {
        var body: [Box] = []
        for y in [-2, 1] {
            let side = y < 0 ? -1 : 1, swing = walking ? (beat & 1 == 0 ? side : -side) : 0, lift = walking && beat == (side == 1 ? 3 : 1) ? 1 : 0
            body.append(.init(swing - 1, y, lift + 1, 2, 2, 5 - lift, scoutShade))
            body.append(.init(swing - 1, y, lift, 3, 2, 1, 0x2D5562))
        }
        body += scoutTorso
        body += scanning ? scannerRaised : scannerLowered
        body += scoutHead
        return body
    }
}

private extension Box {
    init(_ x: Int, _ y: Int, _ z: Int, _ w: Int, _ d: Int, _ h: Int, _ color: UInt32, _ material: VoxelEngine.Material = .matte, glow: UInt8 = 0) {
        let low = SIMD3(Float(x), Float(y), Float(z))
        self.init(low: low, high: low + SIMD3(Float(w), Float(d), Float(h)), color: color, material: material, emission: glow)
    }
}

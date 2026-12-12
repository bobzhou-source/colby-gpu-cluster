import CoreGraphics

/// Props share the buildings' timber, slate and muted brass palette. Dimensions
/// are native texels (36 per world unit, 12 on the larger islands).
enum CityVoxelProps {
    private static let iron: UInt32 = 0x34363D
    private static let ironEdge: UInt32 = 0x53545C
    private static let brass: UInt32 = 0xA47849
    private static let wood: UInt32 = 0xB47B4D
    private static let woodEdge: UInt32 = 0xC6945D
    private static let endGrain: UInt32 = 0x825137

    static let lanternLightHeight: Float = 101.0 / 36.0
    static let lanternLightColor: UInt32 = 0xFFC779

    static func lantern(emission: UInt8) -> CityVoxelStack {
        var stack = CityVoxelStack()
        // Cast foot, fluted post, and brass ferrules under the glass housing.
        stack.box(-7, -7, 0, 14, 14, 2, 0x777079, material: .stone)
        stack.box(-5, -5, 2, 10, 10, 4, iron, material: .metal)
        stack.box(-3, -3, 6, 6, 6, 10, ironEdge, material: .metal)
        stack.box(-2, -2, 16, 4, 4, 67, iron, material: .metal)
        stack.box(1, -1, 20, 1, 2, 59, ironEdge, material: .metal)
        stack.box(-3, -3, 81, 6, 6, 4, brass, material: .metal)
        stack.box(-4, -4, 85, 8, 8, 4, iron, material: .metal)
        stack.box(-6, -6, 89, 12, 12, 3, brass, material: .metal)
        stack.box(-8, -8, 92, 16, 16, 2, iron, material: .metal)
        stack.box(-7, -7, 94, 14, 14, 15, 0xD28E50, material: .glass, emission: emission / 2)
        // Warm inner pane bands framed by the four dark lantern ribs.
        for rib in [-8, 6] {
            stack.box(rib, -8, 94, 2, 2, 15, iron, material: .metal)
            stack.box(rib, 6, 94, 2, 2, 15, iron, material: .metal)
        }
        stack.box(-3, 7, 97, 6, 1, 9, lanternLightColor, material: .glass, emission: emission)
        stack.box(7, -3, 97, 1, 6, 9, lanternLightColor, material: .glass, emission: emission)
        stack.box(-10, -10, 109, 20, 20, 2, ironEdge, material: .metal)
        stack.box(-8, -8, 111, 16, 16, 2, iron, material: .slate)
        stack.box(-6, -6, 113, 12, 12, 2, iron, material: .slate)
        stack.box(-4, -4, 115, 8, 8, 2, ironEdge, material: .metal)
        stack.box(-1, -1, 117, 2, 2, 3, brass, material: .metal)
        return stack
    }

    /// Bench length runs along +X; back slats are on the +Y side.
    static func bench() -> CityVoxelStack {
        var stack = CityVoxelStack()
        for end in [-14, 11] {
            stack.box(end, -6, 0, 3, 4, 2, ironEdge, material: .metal)
            stack.box(end, 3, 0, 3, 4, 2, ironEdge, material: .metal)
            stack.box(end, -5, 2, 3, 2, 9, iron, material: .metal)
            stack.box(end, 4, 2, 3, 2, 22, iron, material: .metal)
            stack.box(end, -5, 9, 3, 11, 2, iron, material: .metal)
            stack.box(end, -4, 13, 2, 2, 5, iron, material: .metal)
            stack.box(end, -4, 17, 2, 10, 2, ironEdge, material: .metal)
        }
        for slat in 0..<3 {
            stack.box(-18, -6 + slat * 5, 11, 36, 4, 2, slat == 0 ? woodEdge : wood, material: .wood)
        }
        stack.box(-18, 5, 17, 36, 2, 3, wood, material: .wood)
        stack.box(-18, 6, 22, 36, 2, 3, woodEdge, material: .wood)
        return stack
    }

    /// Terracotta pot with a stepped belly, dark soil and lip glaze. Four
    /// coarse tuft silhouettes keep repeated pots distinct without a unique cache entry per site.
    static func planter(variant: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-6, -6, 0, 12, 12, 2, 0x774F40, material: .stone)
        stack.box(-7, -7, 2, 14, 14, 7, 0xB37957, material: .stone)
        stack.box(-9, -9, 9, 18, 18, 2, 0x875749, material: .stone)
        stack.box(-9, -9, 11, 18, 18, 2, 0xCF9774, material: .stone)
        stack.box(-7, -7, 13, 14, 14, 1, 0x554537, material: .matte)
        for (i, center) in [(-5, -2), (0, 1), (4, -3), (3, 4)].enumerated() {
            let x = center.0, y = center.1
            let height = 4 + (variant + i * 3) % 5
            stack.box(x - 1, y - 1, 14, 3, 3, height, 0x577847, material: .foliage)
            stack.box(x - 2, y - 2, 14 + height / 2, 5, 5, 2, 0x749456, material: .foliage)
            stack.box(x, y, 14 + height, 2, 2, 2, i == variant ? 0xDB9A9E : 0x8EA269, material: .foliage)
        }
        return stack
    }

    static func hydrant() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let red: UInt32 = 0xB65B4B
        stack.box(-4, -4, 0, 8, 8, 3, 0x79473F, material: .metal)
        stack.box(-3, -3, 3, 6, 6, 13, red, material: .metal)
        stack.box(-4, -4, 15, 8, 8, 2, 0xD08065, material: .metal)
        stack.box(-3, -3, 17, 6, 6, 3, red, material: .metal)
        stack.box(-1, -1, 20, 2, 2, 2, brass, material: .metal)
        stack.box(3, -2, 8, 3, 4, 4, red, material: .metal)
        stack.box(5, -2, 8, 2, 4, 4, 0xD08065, material: .metal)
        stack.box(-2, 3, 8, 4, 3, 4, red, material: .metal)
        stack.box(-2, 5, 8, 4, 2, 4, 0xD08065, material: .metal)
        return stack
    }

    static func mailbox() -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-2, -2, 0, 4, 4, 20, iron, material: .metal)
        stack.box(-7, -4, 20, 14, 8, 6, 0x537983, material: .metal)
        stack.box(-7, -3, 26, 14, 6, 2, 0x7298A0, material: .metal)
        stack.box(-7, -2, 28, 14, 4, 1, 0x7298A0, material: .metal)
        stack.box(7, -3, 21, 1, 6, 5, 0x41606C, material: .metal)
        stack.box(8, -2, 24, 1, 4, 1, 0xA4BBC0, material: .metal)
        stack.box(3, 4, 24, 1, 1, 9, 0xDFA07C, material: .metal)
        stack.box(3, 4, 31, 4, 1, 2, 0xCE6E5B, material: .metal)
        return stack
    }

    static func loadingPallet() -> CityVoxelStack {
        var stack = CityVoxelStack()
        for runner in [-11, 8] {
            stack.box(-16, runner, 0, 32, 3, 2, endGrain, material: .wood)
        }
        for slat in stride(from: -15, through: 12, by: 6) {
            stack.box(slat, -13, 2, 5, 26, 2, wood, material: .wood)
        }
        crate(&stack, x: -10, y: -8, z: 4, w: 20, d: 17, h: 12)
        crate(&stack, x: -5, y: -8, z: 16, w: 12, d: 11, h: 8)
        return stack
    }

    private static func crate(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, w: Int, d: Int, h: Int) {
        stack.box(x, y, z, w, d, h, wood, material: .wood)
        // Board joints run under the assembly cleats; one small pale shipping label.
        for seam in stride(from: y + 4, to: y + d, by: 4) {
            stack.box(x + 1, seam, z + h, w - 2, 1, 1, endGrain, material: .wood)
        }
        for edge in [x, x + w - 2] {
            stack.box(edge, y - 1, z, 2, d + 2, h + 2, woodEdge, material: .wood)
        }
        stack.box(x + 2, y + d, z, w - 4, 1, 2, endGrain, material: .wood)
        stack.box(x + 2, y + d, z + h - 2, w - 4, 1, 2, woodEdge, material: .wood)
        stack.box(x + w / 2 - 2, y + d, z + 3, 4, 1, 3, 0xDECCA2, material: .matte)
    }

    static func serverRack() -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-9, -8, 0, 18, 16, 3, iron, material: .metal)
        stack.box(-9, -8, 3, 18, 15, 27, 0x575661, material: .metal)
        stack.box(-10, -9, 30, 20, 18, 2, ironEdge, material: .metal)
        stack.box(-9, 7, 3, 18, 2, 27, 0x2E303A, material: .metal)
        for side in [-9, 7] {
            stack.box(side, 9, 3, 2, 1, 27, ironEdge, material: .metal)
        }
        for row in 0..<5 {
            let z = 5 + 5 * row
            stack.box(-6, 9, z, 12, 1, 3, 0x646570, material: .metal)
            stack.box(-4, 10, z + 1, 5, 1, 1, 0x333640, material: .metal)
            stack.box(3, 10, z + 1, 2, 1, 1, row == 1 ? 0xEDB365 : 0x8BC7B1, material: .glass, emission: 64)
        }
        stack.box(9, -6, 7, 1, 2, 18, 0x3D3E49, material: .metal)
        stack.box(9, -2, 7, 1, 2, 18, 0x3D3E49, material: .metal)
        return stack
    }

    static let islandScale: CGFloat = 3
    static let islandTexelsPerUnit: CGFloat = 12

    /// A fractured slate shelf under each civic yard: cross-sections retreat
    /// toward an off-centre spine, interrupted by short outcrops rather than
    /// an even pyramid taper. The grass crown is at z=0.
    static func island(width: Int, depth: Int, variant: Int) -> CityVoxelStack {
        let section: [(z: Int, h: Int, span: Int, shiftX: Int, shiftY: Int, color: UInt32)] = [
            (-81, 12, 33, -10, 4, 0x485264),
            (-69, 10, 48, -8, 3, 0x526075),
            (-59, 13, 59, -6, 1, 0x485367),
            (-46, 12, 69, -4, 0, 0x626B7A),
            (-34, 10, 82, -2, 2, 0x515A70),
            (-24, 9, 89, -1, 0, 0x6B7281),
            (-15, 7, 95, 0, 0, 0x777580),
            (-8, 5, 97, 0, 0, 0x88735E),
            (-3, 3, 99, 0, 0, 0x7D8A60),
        ]
        var stack = CityVoxelStack()
        for (index, layer) in section.enumerated() {
            let wholeWidth = max(1, width * layer.span / 100)
            let wholeDepth = max(1, depth * layer.span / 100)
            let centerX = width * layer.shiftX / 100
            let centerY = depth * layer.shiftY / 100
            let firstY = centerY - wholeDepth / 2
            let stripCount = min(wholeDepth, 11)
            let material: CityVoxelMaterial = index < 7 ? .slate : index == 7 ? .stone : .foliage
            for strip in 0..<stripCount {
                let y0 = firstY + wholeDepth * strip / stripCount
                let y1 = firstY + wholeDepth * (strip + 1) / stripCount
                let endDistance = min(strip, stripCount - 1 - strip)
                let cut = wholeWidth * max(0, 2 - endDistance) / 21
                // Use neighbouring strata's same seam seed for the upper two
                // profiles so the turf overhang stays attached to the soil.
                let seed = (index < 7 ? index : 7) * 71 + strip * 43 + variant * 151
                let edgeWidth = max(1, wholeWidth / (index >= 7 ? 52 : 19))
                let pull = (seed * seed % 97) * edgeWidth / 97
                let push = (seed * 37 % 83) * edgeWidth / 83
                let x0 = centerX - wholeWidth / 2 + cut + pull
                let x1 = centerX + wholeWidth / 2 - cut - push
                guard x1 > x0 else { continue }
                stack.box(x0, y0, layer.z, x1 - x0, y1 - y0, layer.h, layer.color, material: material, ao: index < 7 ? 12 : 3)
                if index < 7 && strip % 3 == 1 && y1 - y0 > 4 {
                    let ledge = max(1, min(edgeWidth, (width + depth) / 80))
                    let tint: UInt32 = index.isMultiple(of: 2) ? 0x626B83 : 0x76798B
                    stack.box(x1, y0 + 1, layer.z + 2, ledge, y1 - y0 - 3, 3, tint, material: .slate, ao: 8)
                }
            }
        }
        // Flat limestone setts on a narrow path, not a second full platform.
        let pathY = depth / 3
        let tileWidth = max(1, width / 14)
        let tileDepth = max(1, depth / 12)
        for tile in -4...4 {
            let stone: UInt32 = (tile + variant).isMultiple(of: 3) ? 0xA69A86 : 0xB6A992
            stack.box(tile * tileWidth, pathY, 0, max(1, tileWidth - 2), tileDepth, 1, stone, material: .stone)
        }
        return stack
    }

    /// Cool, low-angle spill onto the cliff's two inward-facing profiles.
    static func chasmBounce(width: Int, depth: Int, night: Double) -> [CityPixelLight] {
        let w = Float(width), d = Float(depth)
        let radius = max(w, d) * 0.72
        let intensity = 0.10 + 0.38 * Float(night)
        return [
            CityPixelLight(position: SIMD3(w * 0.67, d * 0.02, -61), color: 0xA3BEFF, radius: radius, intensity: intensity),
            CityPixelLight(position: SIMD3(w * 0.08, d * 0.76, -49), color: 0xB6A5F3, radius: radius, intensity: intensity * 0.7),
        ]
    }
}

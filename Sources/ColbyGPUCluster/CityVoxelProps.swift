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

    static let campgroundScale: CGFloat = 2
    static let campTentSites = [(-39, -14), (39, -7), (14, 35)]
    private static let tentColors: [UInt32] = [0xD68765, 0x77A7A3, 0xC6A267]
    /// Texel pivots of the separately depth-sorted camp parts. Each stack
    /// below is authored relative to its pivot, at `campgroundScale`.
    static let campBenchPivots = [(25, -25), (-8, 26)]
    static let campThermosPivot = (20, -14)
    static let campBedrollPivot = (22, 10)

    /// Stone fire ring and crossed logs; the flame is a clocked overlay.
    static func campHearth() -> CityVoxelStack {
        var stack = CityVoxelStack()
        for (x, y) in [(9, 0), (4, 8), (-5, 8), (-9, 0), (-4, -8), (5, -8)] {
            stack.box(x - 2, y - 2, 0, 4, 4, 3, 0xA39C8D, material: .stone)
            stack.box(x - 1, y - 2, 3, 3, 3, 1, 0xC1B4A1, material: .stone)
        }
        stack.box(-6, -1, 0, 12, 3, 2, 0x58483E, material: .wood)
        stack.box(-1, -6, 2, 3, 12, 2, 0x6B5141, material: .wood)
        return stack
    }

    /// One ridge tent with its groundsheet and backpack, centred on its site.
    static func campTent(index: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let canvas = tentColors[index]
        stack.box(-17, -14, 0, 34, 28, 1, 0xA69C77)
        stack.box(-15, -12, 1, 30, 24, 1, canvas)
        for lift in 0..<12 {
            let half = 12 - lift
            let z = 2 + lift * 2
            stack.box(-15, -half, z, 30, 2 * half, 2, canvas)
            if half > 7 {
                stack.box(14, -half + 7, z, 1, 2 * (half - 7), 2, 0x424A49)
            }
        }
        stack.box(-17, 0, 23, 34, 2, 2, endGrain, material: .wood)
        stack.box(19, 13, 0, 5, 5, 7, 0x9B5C53)
        stack.box(18, 13, 6, 7, 5, 2, 0xBC7564)
        return stack
    }

    /// Log benches; the second carries a waiting mug.
    static func campBench(index: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let (px, py) = campBenchPivots[index]
        if index == 0 {
            stack.box(16 - px, -27 - py, 0, 19, 5, 4, endGrain, material: .wood)
            stack.box(18 - px, -28 - py, 4, 17, 6, 2, wood, material: .wood)
        } else {
            stack.box(-17 - px, 24 - py, 0, 17, 5, 5, wood, material: .wood)
            stack.box(-3 - px, 25 - py, 5, 3, 3, 3, 0xDED2B6)
        }
        return stack
    }

    static func campThermos() -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-2, -2, 0, 4, 4, 7, 0x698F83, material: .metal)
        return stack
    }

    /// The rolled sleeping mat left out when nobody is camping.
    static func campBedroll() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let (px, py) = campBedrollPivot
        stack.box(15 - px, 6 - py, 0, 14, 9, 2, 0x719A8D)
        stack.box(17 - px, 6 - py, 2, 10, 9, 1, 0x94B6A2)
        stack.box(22 - px, 5 - py, 1, 2, 11, 3, 0x5C7469)
        return stack
    }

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
            stack.box(3, 10, z + 1, 2, 1, 1, 0x556665, material: .glass)
        }
        stack.box(9, -6, 7, 1, 2, 18, 0x3D3E49, material: .metal)
        stack.box(9, -2, 7, 1, 2, 18, 0x3D3E49, material: .metal)
        return stack
    }

    static let islandScale: CGFloat = 3
    static let islandTexelsPerUnit: CGFloat = 12

    /// The deep keel sits toward the near corner: a centred point would
    /// disappear behind the lawn at the camera's 3.4:5.5 pitch.
    private static func keel(_ width: Int, _ depth: Int) -> Int {
        max(100, min(width, depth) * 69 / 100)
    }

    nonisolated static func islandDepth(for plot: CityPlot) -> CGFloat {
        let w = Int((plot.w * islandTexelsPerUnit).rounded())
        let d = Int((plot.d * islandTexelsPerUnit).rounded())
        return CGFloat(keel(w, d) + 17) / islandTexelsPerUnit
    }

    /// `era` is the CPU node's runtime era: longer runs grow bigger, brighter
    /// crystal clusters, a taller machinery stack and a thicker waterfall mist.
    static func island(width: Int, depth: Int, variant: Int, waterfall: Bool = false,
                       era: CityRuntimeEra = .idle) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let rank = era.rawValue
        let x0 = -width / 2, y0 = -depth / 2
        let x1 = x0 + width, y1 = y0 + depth
        let length = keel(width, depth)
        let cols = max(1, width / 27), rows = max(1, depth / 27)
        let spillY = y0 + depth * 42 / 100
        let channel = max(4, depth / 23)

        // Deep shadow in the joints, then a field of uneven basalt teeth.
        stack.box(x0 + 2, y0 + 2, -23, width - 4, depth - 4, 16, 0x393B4E, material: .slate)
        for row in 0..<rows {
            let y = y0 + depth * row / rows
            let d = y0 + depth * (row + 1) / rows - y
            for col in 0..<cols {
                let x = x0 + width * col / cols
                let w = x0 + width * (col + 1) / cols - x
                let seed = ((col * 47 + row * 137 + variant * 59 + 17) * 7919) % 1009
                let dx = abs(100 * (2 * col + 1) / (2 * cols) - 78)
                let dy = abs(100 * (2 * row + 1) / (2 * rows) - 77)
                let retreat = max(dx, dy) + (dx + dy) / 3
                let height = min(100, max(24, 112 - retreat - seed % 22)) * length / 100
                let nearX = col == cols - 1, nearY = row == rows - 1
                let inSpill = waterfall && nearX && y + d > spillY - channel && y < spillY + channel
                let insetX = nearX ? (inSpill ? 5 : seed % 4) : 0
                let insetY = nearY ? seed / 5 % 4 : 0
                crag(&stack, x: x, y: y, w: w - insetX, d: d - insetY, height: height, seed: seed)
                if nearX && !inSpill && (row + variant) % 3 != 1 {
                    moss(&stack, x: x1 - insetX, y: y + d / 2, acrossX: false, seed: seed)
                }
                if nearY && (col + variant) % 3 != 2 {
                    moss(&stack, x: x + w / 2, y: y1 - insetY, acrossX: true, seed: seed)
                }
                if (nearY && col == cols / 3) || (nearX && row == rows * 2 / 3 && !inSpill) {
                    crystal(&stack, x: x + w / 2, y: y + d / 2, z: -height, blue: nearX, rank: rank)
                } else if rank >= 2, (nearY && col == cols * 2 / 3) || (nearX && row == rows / 3 && !inSpill) {
                    crystal(&stack, x: x + w / 2, y: y + d / 2, z: -height, blue: !nearX, rank: rank - 1)
                }
            }
        }

        // Individually jointed coping above a recessed dark drip moulding.
        stack.box(x0, y0, -9, width, depth, 3, 0x474A55, material: .stone)
        stack.box(x0, y0, -6, width, depth, 6, 0xA5AA70, material: .foliage)
        for side in [false, true] {
            let span = side ? width : depth
            let count = max(1, span / 12)
            for i in 0..<count {
                let a = span * i / count
                let b = span * (i + 1) / count
                let color: UInt32 = (i + variant) % 3 == 0 ? 0x8A909D : 0x797F8D
                for edge in [0, (side ? depth : width) - 5] {
                    let x = x0 + (side ? a : edge), y = y0 + (side ? edge : a)
                    stack.box(x, y, -6, side ? b - a : 5, side ? 5 : b - a, 6, color, material: .stone)
                    stack.box(x, y, -6, side ? 1 : 5, side ? 5 : 1, 6, 0x525967, material: .stone)
                }
            }
        }
        for i in 0..<(width * depth / 180) {
            let seed = i * 173 + variant * 71
            let x = x0 + 7 + (seed * 37 % max(1, width - 18))
            let y = y0 + 7 + (seed * seed % 10007) % max(1, depth - 18)
            let tint: UInt32 = i % 3 == 0 ? 0xB9B979 : 0x959E62
            stack.box(x, y, -1, 2 + seed % 4, 1 + i % 3, 1, tint, material: .foliage)
            if i % 4 == 0 {
                stack.box(x + 1, y, 0, 1, 1, 2, 0x85934F, material: .foliage)
                stack.box(x + 3, y + 1, 0, 1, 1, 1, 0xD0C887, material: .foliage)
            }
        }
        let tile = max(1, width / 14)
        for i in -4...4 {
            let stone: UInt32 = (i + variant).isMultiple(of: 3) ? 0xA69A86 : 0xB6A992
            stack.box(i * tile, depth / 3, 0, tile - 2, depth / 12, 1, stone, material: .stone)
        }
        if waterfall {
            let run = max(10, width / 9)
            for bank in [-1, 1] {
                let y = spillY + bank * (channel + 2)
                stack.box(x1 - run, y - 2, 0, run - 1, 4, 2, 0x717F58, material: .foliage)
                stack.box(x1 - 8, y - 2, 1, 5, 4, 3, 0x8E956D, material: .stone)
            }
            stack.box(x1 - run, spillY - channel, 0, run, 2 * channel, 1, 0x5A93AD, material: .glass)
            for dy in stride(from: -channel, to: channel, by: 3) {
                let reach = 2 + (dy + channel) % 7
                let color: UInt32 = reach < 5 ? 0xD0EFF0 : 0x91CBD7
                stack.box(x1 - reach, spillY + dy, -2, reach + 1, 3, 3, color, material: .glass)
            }
            // Mist off the lip: a plume per era step, drifting outward as it falls.
            for puff in 0..<(1 + rank * 2) {
                let y = spillY - channel + (puff * 7 + variant * 3) % max(1, 2 * channel)
                let fall = 6 + puff * 5
                let size = 3 + puff % 3 + rank / 2
                let color: UInt32 = puff.isMultiple(of: 2) ? 0xE4F5F6 : 0xC6E6EC
                stack.box(x1 + 1 + puff % 4, y - size / 2, -fall - size, size, size, size, color,
                          material: .glass, emission: UInt8(min(90, 18 + rank * 12)))
            }
        }
        if rank > 0 { machinery(&stack, x: x1 - 20, y: y0 + 10, rank: rank) }
        return stack
    }

    /// The island's compute shed on its back-right shoulder, growing with the
    /// era: plinth, louvred housing, roof fans, status LEDs and a signal mast.
    private static func machinery(_ stack: inout CityVoxelStack, x: Int, y: Int, rank: Int) {
        let w = 10 + rank * 2, d = 8 + rank, housing = 4 + rank * 2
        let x0 = x - w / 2, y0 = y - d / 2
        let lamp: UInt32 = rank >= 4 ? 0x9FE7FF : 0xFFB45E
        stack.box(x0 - 1, y0 - 1, 0, w + 2, d + 2, 1, 0x4A4F5E, material: .stone)
        stack.box(x0, y0, 1, w, d, housing, 0x5D6272, material: .metal)
        for louvre in stride(from: 2, to: w - 2, by: 3) {
            stack.box(x0 + louvre, y0 + d, 2, 1, 1, housing - 3, 0x9AA1AF, material: .metal)
        }
        for led in 0..<rank {
            stack.box(x0 + w, y0 + 2 + led * 2, housing - 2, 1, 1, 1, lamp, material: .glass, emission: 170)
        }
        stack.box(x0 - 1, y0 - 1, housing + 1, w + 2, d + 2, 1, 0x7B8191, material: .metal)
        for fan in 0..<max(1, min(3, (rank + 1) / 2)) {
            let fx = x0 + 4 + fan * 6, fy = y0 + d / 2
            stack.box(fx - 2, fy - 2, housing + 2, 5, 5, 1, 0x3D4150, material: .metal)
            stack.box(fx - 1, fy, housing + 3, 3, 1, 1, 0xA9B0BD, material: .metal)
            stack.box(fx, fy - 1, housing + 3, 1, 3, 1, 0xA9B0BD, material: .metal)
        }
        let mast = 3 + rank * 4
        let mx = x0 + w - 3, my = y0 + 2
        stack.box(mx, my, housing + 2, 2, 2, mast, 0x3D4150, material: .metal)
        if rank >= 3 {
            stack.box(mx - 3, my, housing + 2 + mast * 2 / 3, 8, 1, 1, 0x8C93A3, material: .metal)
        }
        stack.box(mx - 1, my - 1, housing + 2 + mast, 4, 4, 2, lamp, material: .glass,
                  emission: UInt8(min(255, 120 + rank * 26)))
    }

    private static func crag(_ stack: inout CityVoxelStack, x: Int, y: Int, w: Int, d: Int, height: Int, seed: Int) {
        let upper: UInt32 = seed % 3 == 0 ? 0x747787 : 0x676D80
        let lower: UInt32 = seed % 2 == 0 ? 0x494F68 : 0x555E76
        let shoulder = min(height / 2, 22 + seed % 14)
        let breakZ = shoulder + (height - shoulder) * (4 + seed % 3) / 10
        var top = 8
        for (bottom, cut, tone) in [(shoulder, 1, upper), (breakZ, 2, lower),
                                    (height - (height - breakZ) / 2, 4, UInt32(0x434C65)),
                                    (height, 8, UInt32(0x3C435D))] {
            let bevel = max(2, min(w, d) / 6)
            let left = x + cut, back = y + cut
            let span = w - 2 * cut, depth = d - 2 * cut
            let h = bottom - top
            // Chamfered cross section; offset highlights fracture each
            // exposed face instead of striping the entire island.
            stack.box(left + bevel, back, -bottom, span - 2 * bevel, depth, h, tone, material: .slate)
            stack.box(left, back + bevel, -bottom, span, depth - 2 * bevel, h, tone, material: .slate)
            stack.box(left + 2, back + 2, -bottom, span - 4, depth - 4, h, tone, material: .slate)
            if h > 7 {
                let facet: UInt32 = cut == 1 ? 0x848897 : 0x626C85
                let z = -bottom + h / 4
                stack.box(left + bevel + seed % 3, back + depth, z, span / 3, 1, h / 2, facet, material: .slate)
                stack.box(left + span, back + bevel, z + 2, 1, depth / 3, h / 3, facet, material: .slate)
                stack.box(left + bevel, back + depth - 1, -bottom, span - 2 * bevel, 1, 2, 0x373F56, material: .slate)
            }
            top = bottom
        }
    }

    private static func moss(_ stack: inout CityVoxelStack, x: Int, y: Int, acrossX: Bool, seed: Int) {
        func tuft(_ along: Int, _ out: Int, _ z: Int, _ span: Int, _ depth: Int, _ h: Int, _ color: UInt32) {
            stack.box(x + (acrossX ? along : out), y + (acrossX ? out : along), z,
                      acrossX ? span : depth, acrossX ? depth : span, h, color, material: .foliage)
        }
        let base = -13 - seed % 12
        tuft(-8, -5, base, 16, 7, 3, 0x667748)
        tuft(-6, -3, base + 3, 9, 5, 2, 0x99A761)
        for i in 0..<3 {
            let steps = 3 + (seed / (i + 1)) % 9
            for j in 0..<steps {
                let t = seed + i * 19 + j
                let along = i * 5 - 6 + (t / 3) % 2
                tuft(along, 1, base - 4 * (j + 1), 1 + (j < 3 ? 1 : 0), 1, 5, 0x506346)
                let leaf: UInt32 = t % 3 == 0 ? 0x90A159 : 0x71844C
                tuft(along + (t % 2 == 0 ? -2 : 1), 1, base - 4 * j - 3, 2, 2, 2, leaf)
            }
        }
    }

    /// A hanging crystal cluster; `rank` (the runtime era) lengthens the
    /// shards, adds two more from Campus on, and brightens them.
    private static func crystal(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, blue: Bool, rank: Int = 0) {
        let body: UInt32 = blue ? 0x67A7BE : 0x968ACD
        let glint: UInt32 = blue ? 0xACDFE3 : 0xD4C5F7
        let grow = 100 + 16 * rank
        let glow = UInt8(min(160, 64 + rank * 18)), shine = UInt8(min(220, 98 + rank * 24))
        var shards = [(0, 0, 14), (-4, 3, 7), (3, -3, 9)]
        if rank >= 3 { shards += [(5, 3, 6), (-3, -4, 8)] }
        for (dx, dy, base) in shards {
            let h = base * grow / 100
            stack.box(x + dx - 2, y + dy - 2, z - h, 5, 5, h + 4, body, material: .glass, emission: glow)
            stack.box(x + dx, y + dy + 2, z - h, 2, 1, h, glint, material: .glass, emission: shine)
            stack.box(x + dx - 1, y + dy - 1, z - h - 3, 3, 3, 3, body, material: .glass, emission: glow &+ 10)
        }
    }

    static func chasmBounce(width: Int, depth: Int, night: Double) -> [CityPixelLight] {
        let w = Float(width), d = Float(depth), drop = Float(keel(width, depth))
        let intensity = 0.15 + 0.39 * Float(night)
        return [
            CityPixelLight(position: SIMD3(w * 0.61, d * 0.17, -drop * 0.77), color: 0x8ACDE9,
                           radius: drop * 0.88, intensity: intensity),
            CityPixelLight(position: SIMD3(-w * 0.15, d * 0.62, -drop * 0.61), color: 0xB9A6F5,
                           radius: drop * 0.84, intensity: intensity * 0.8),
        ]
    }
}

import Foundation
import CoreGraphics

private extension CityScale.Extent { var dimensions: (Int, Int, Int) { (lengthTexels, widthTexels, heightTexels) } }

/// Props share the buildings' timber, slate and muted brass palette. Street
/// props use ground texels; the larger camp and island stamps use coarser grids.
enum CityVoxelProps {
    static let iron: UInt32 = 0x34363D
    static let ironEdge: UInt32 = 0x53545C
    static let brass: UInt32 = 0xA47849
    static let wood: UInt32 = 0xB47B4D
    static let woodEdge: UInt32 = 0xC6945D
    static let endGrain: UInt32 = 0x825137

    static let barricadeLength = CityScale.humanShoulderTexels * 4
    static let barricadeDepth = CityScale.humanShoulderTexels + 4
    static let barricadeHeight = CityScale.humanHeightTexels
    static let barricadeConeX = barricadeLength / 2 + 5
    static let barricadeConeY = 4

    static func hazardBarricade(beaconOn: Bool) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let half = barricadeLength / 2
        let boardTop = barricadeHeight - 6
        for x in [-half + 6, half - 9] {
            for step in 0..<4 {
                let spread = barricadeDepth / 2 - step
                stack.box(x, -spread, 4 * step, 3, 3, 5, endGrain, material: .wood)
                stack.box(x, spread - 3, 4 * step, 3, 3, 5, wood, material: .wood)
            }
            stack.box(x, -4, 8, 3, 8, 2, woodEdge, material: .wood)
        }
        stack.box(-half, -2, boardTop - 6, barricadeLength, 4, 6, wood, material: .wood)
        for row in 0..<6 {
            for (stripe, x) in stride(from: -half - 8 + row, to: half, by: 4).enumerated() {
                let start = max(-half, x), width = min(half, x + 4) - start
                stack.box(start, 1, boardTop - 6 + row, width, 2, 1,
                          stripe.isMultiple(of: 2) ? 0xD86531 : 0xEEE2C4, material: .wood)
            }
        }
        let lampX = half - 10
        stack.box(lampX, -3, boardTop, 6, 6, 2, iron, material: .metal)
        stack.box(lampX + 1, -2, boardTop + 2, 4, 4, 3, 0xFFAA39, material: .glass, emission: beaconOn ? 245 : 70)
        stack.box(lampX + 2, -1, boardTop + 5, 2, 2, 1, 0xF9C35C, material: .glass, emission: beaconOn ? 255 : 96)

        let (cx, cy) = (barricadeConeX, barricadeConeY)
        stack.box(cx - 6, cy - 6, 0, 12, 12, 2, iron, material: .metal)
        for (z, half, height) in [(2, 4, 3), (5, 3, 3), (8, 2, 2), (10, 1, 3)] {
            stack.box(cx - half, cy - half, z, half * 2, half * 2, height, z == 8 ? 0xEEE2C4 : 0xE97831)
        }
        return stack
    }

    static let constructionCraneFoot = CityScale.humanShoulderTexels * 2
    static let constructionCraneHeight = CityScale.humanHeightTexels * 4

    static func constructionCrane() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let r = constructionCraneFoot / 2
        let boom = constructionCraneHeight - 12
        let yellow: UInt32 = 0xBC8C44
        let dark: UInt32 = 0x715E4B
        stack.box(-r, -r, 0, r * 2, r * 2, 3, iron, material: .metal)
        stack.box(-7, -7, 3, 14, 14, 3, dark, material: .metal)
        for x in [-5, 3] { for y in [-5, 3] { stack.box(x, y, 6, 2, 2, boom - 5, yellow, material: .metal) } }
        for z in stride(from: 8, to: boom - 8, by: 12) {
            for y in [-5, 3] {
                stack.box(-5, y, z, 10, 2, 2, dark, material: .metal)
                for k in 0..<4 { stack.box(-5 + 2 * k, y, z + 2 * k + 2, 3, 2, 3, yellow, material: .metal) }
            }
        }
        stack.box(-8, -6, boom - 9, 13, 12, 4, iron, material: .metal)
        stack.box(-6, 0, boom - 5, 12, 7, 8, 0x54747D, material: .glass)
        stack.box(-7, -1, boom + 3, 14, 9, 2, dark, material: .metal)
        for y in [-4, 2] {
            stack.box(-17, y, boom + 4, 59, 2, 2, yellow, material: .metal)
            stack.box(-17, y, boom + 10, 59, 2, 2, yellow, material: .metal)
            for x in stride(from: -16, to: 42, by: 8) {
                stack.box(x, y, boom + 5, 2, 2, 5, dark, material: .metal)
                stack.box(x + 2, y, boom + 7, 4, 2, 2, yellow, material: .metal)
            }
        }
        stack.box(-17, -5, boom - 2, 9, 10, 6, 0x676671, material: .stone)
        stack.box(32, -2, boom + 1, 6, 4, 3, dark, material: .metal)
        stack.box(34, -1, boom - 24, 2, 2, 25, ironEdge, material: .metal)
        stack.box(33, -2, boom - 28, 5, 4, 4, yellow, material: .metal)
        return stack
    }

    /// Include the lower suspension in the car so the forward cable and
    /// guardrail occlude the rider, not the other way around. Only the
    /// straight extension above the head changes length as the car travels.
    static let hoistHeadroom = CityScale.humanHeightTexels + 5

    static func scaffoldCradle(width: Int, depth: Int, rider: CityVoxelStack? = nil) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let left = -width / 2, back = -depth / 2
        let right = left + width
        stack.box(left, back, -4, width, depth, 2, iron, material: .metal)
        for x in stride(from: left, to: right, by: 4) {
            stack.box(x, back + 1, -2, min(4, right - x), depth - 2, 2,
                      (x - left).isMultiple(of: 8) ? wood : woodEdge, material: .wood)
        }
        if let rider { stack.add(rider, at: .zero, reversed: false) }
        for y in [back, back + depth - 1] {
            stack.box(left, y, -2, width, 1, 2, ironEdge, material: .metal)
            stack.box(left, y, 10, width, 1, 2, ironEdge, material: .metal)
            for x in [left, right - 2] {
                stack.box(x, y, 0, 2, 1, 10, ironEdge, material: .metal)
                stack.box(x, y, 7, 2, 1, 2, 0xB88A4B, material: .metal)
            }
        }
        for x in [left, right - 2] {
            stack.box(x, -2, 0, 2, 4, 3, iron, material: .metal)
            stack.box(x, back, 10, 2, depth, 2, ironEdge, material: .metal)
            stack.box(x, -1, 3, 2, 2, hoistHeadroom - 3, 0x81919B, material: .metal)
        }
        return stack
    }

    static func scaffoldCables(width: Int, height: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        for x in [-width / 2, width / 2 - 2] { stack.box(x, -1, -1, 2, 2, height + 1, 0x81919B, material: .metal) }
        return stack
    }

    private static let lanternGlassZ = CityScale.Prop.streetLamp.heightTexels - 20
    private static let lanternGlassHeight = 10
    static let lanternLightHeight = Float(CityScale.world(lanternGlassZ + lanternGlassHeight / 2))
    static let lanternLightColor: UInt32 = 0xFFC779

    static let campTentSites = [(-78, -28), (78, -14), (28, 70)]
    private static let tentColors: [UInt32] = [0xD68765, 0x77A7A3, 0xC6A267]
    static let campBackpackPivot = (20, 12)
    static let campBenchPivots = [(25, -23), (-16, 25)]
    static let campThermosPivot = (19, -14)
    static let campBedrollPivot = (44, 21)

    static func campHearth() -> CityVoxelStack {
        var stack = CityVoxelStack()
        for (x, y) in [(5, -1), (2, 4), (-5, 4), (-8, -1), (-5, -7), (2, -7)] {
            stack.box(x, y, 0, 3, 3, 2, 0xA39C8D, material: .stone)
            stack.box(x + 1, y, 2, 2, 2, 1, 0xC1B4A1, material: .stone)
        }
        stack.box(-5, -1, 0, 10, 2, 2, 0x58483E, material: .wood)
        stack.box(-1, -5, 2, 2, 10, 2, 0x6B5141, material: .wood)
        return stack
    }

    static let campfireFlameFrameCount = 4
    static let campfireCoalsThreshold = 0.35

    static func campfireCoals() -> CityVoxelStack {
        var stack = campHearth()
        stack.box(-3, -2, 2, 6, 5, 2, 0x4C302B)
        stack.box(-2, -2, 4, 5, 4, 1, 0x8F3525, emission: 126)
        stack.box(-2, 1, 5, 2, 1, 1, 0xE05B26, emission: 206)
        stack.box(1, -2, 5, 2, 1, 1, 0xFFAD41, emission: 230)
        return stack
    }

    static func campfire(frame: Int) -> CityVoxelStack {
        var stack = campfireCoals()
        let (dx, dy, height, side) = switch frame & (campfireFlameFrameCount - 1) {
        case 0: (-1, 0, 11, 8)
        case 1: (0, -1, 12, 7)
        case 2: (1, 0, CityScale.Prop.campfire.heightTexels, 9)
        default: (0, 1, 10, 8)
        }
        let garnet: UInt32 = 0xD83C23
        let orange: UInt32 = 0xF66323
        let gold: UInt32 = 0xFFB528
        let cream: UInt32 = 0xFFF1AA
        stack.box(-3, -2, 5, 6, 5, 2, garnet, emission: 224)
        stack.box(-2, -2, 6, 4, 4, 2, orange, emission: 246)
        stack.box(-3, 0, 6, 2, 2, side - 6, garnet, emission: 227)
        stack.box(-3, 0, side, 1, 1, 1, orange, emission: 240)
        stack.box(2, -2, 6, 1, 2, 3, orange, emission: 231)
        stack.box(dx - 1, dy - 1, 7, 3, 3, height - 8, orange, emission: 247)
        stack.box(dx, dy, height - 2, 2, 2, 2, garnet, emission: 239)
        stack.box(-1, 2, 6, 3, 1, 2, gold, emission: 252)
        stack.box(2, -1, 6, 1, 3, 2, gold, emission: 252)
        stack.box(dx, 1 + dy, 8, 2, 1, height - 9, gold, emission: 255)
        stack.box(0, 2, 6, 2, 1, 1, cream, emission: 255)
        return stack
    }

    static func campTent(index: Int, occupied: Bool = false) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let (w, d, h) = CityScale.Prop.campTent.dimensions
        let x = -w / 2, y = -d / 2
        let canvas = tentColors[index]
        stack.box(x, y, 0, w, d, 1, 0xA69C77)
        stack.box(x + 2, y + 2, 1, w - 4, d - 4, 1, canvas)
        let lifts = (h - 2) / 2
        for lift in 0..<lifts {
            let half = 1 + (d / 2 - 3) * (lifts - 1 - lift) / (lifts - 1)
            let z = 2 + lift * 2
            stack.box(x + 2, -half, z, w - 4, 2 * half, 2, canvas, emission: occupied ? 32 : 0)
            if half >= 5 {
                let opening = half / 2
                stack.box(x + w - 3, -opening, z, 1, 2 * opening, 2, occupied ? 0xFFB861 : 0x424A49, emission: occupied ? 210 : 0)
            }
        }
        stack.box(x, -1, h - 2, w, 2, 2, endGrain, material: .wood)
        let pack = CityScale.Prop.campBackpack
        let (px, py) = campBackpackPivot
        let left = px - pack.lengthTexels / 2, back = py - pack.widthTexels / 2
        stack.box(left, back, 0, pack.lengthTexels, pack.widthTexels, pack.heightTexels - 1, 0x9B5C53)
        stack.box(left + 1, back, pack.heightTexels - 1, pack.lengthTexels - 2, pack.widthTexels, 1, 0xBC7564)
        return stack
    }

    static func campBench(index: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let (w, d, seat) = CityScale.Prop.campLogBench.dimensions
        let x = -w / 2, y = -d / 2
        stack.box(x + 1, y + 1, 0, w - 2, d - 2, seat - 1, woodEdge, material: .wood)
        stack.box(x, y, 1, w, d, seat - 2, endGrain, material: .wood)
        stack.box(x, y + 1, seat - 1, w, d - 2, 1, wood, material: .wood)
        if index == 1 {
            let mug = CityScale.Prop.campMug
            stack.box(x + w - 4, -1, seat, mug.lengthTexels - 1, mug.widthTexels, mug.heightTexels, 0xDED2B6)
            stack.box(x + w - 2, 0, seat + 1, 1, 1, 1, 0xDED2B6)
        }
        return stack
    }

    static func campThermos() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let (w, d, h) = CityScale.Prop.campThermos.dimensions
        stack.box(-w / 2, -d / 2, 0, w, d, h - 1, 0x698F83, material: .metal)
        stack.box(-w / 2, -d / 2, h - 1, w, d, 1, 0x94B6A2, material: .metal)
        return stack
    }

    static func campBedroll() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.campBedroll
        let w = size.lengthTexels, d = size.widthTexels
        stack.box(-w / 2, 1 - d / 2, 0, w, d - 2, 2, 0x719A8D)
        stack.box(2 - w / 2, 1 - d / 2, 2, w - 4, d - 2, 1, 0x94B6A2)
        stack.box(-1, -d / 2, 1, 2, d, 2, 0x5C7469)
        return stack
    }

    /// The footing stays bolted down; a fractured shaft kinks along the curb.
    static func brokenLantern() -> CityVoxelStack {
        var s = CityVoxelStack()
        s.box(-6, -6, 0, 12, 12, 2, 0x777079, material: .stone)
        s.box(-3, -3, 2, 6, 6, 9, iron, material: .metal)
        for i in 0..<7 {
            s.box(i * 4, -2, 9 - i, 5, 4, 4, iron, material: .metal)
            s.box(i * 4, -1, 13 - i, 4, 1, 1, ironEdge, material: .metal)
        }
        s.box(26, -6, 0, 2, 12, 12, brass, material: .metal)
        s.box(28, -5, 1, 9, 10, 9, 0x483B40, material: .glass)
        s.box(30, 4, 3, 4, 2, 4, 0xFF7030, emission: 206)
        s.box(37, -6, 0, 3, 12, 12, iron, material: .metal)
        return s
    }

    static func derelictLantern() -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-6, -6, 0, 12, 12, 3, 0x777079, material: .stone)
        stack.box(-3, -3, 3, 6, 6, 7, iron, material: .metal)
        for step in 0..<12 {
            let x = step * 2
            let z = 9 + step * 3
            stack.box(x - 2, -2, z, 5, 4, 5, iron, material: .metal)
            stack.box(x + 2, -1, z + 1, 1, 2, 3, ironEdge, material: .metal)
        }
        stack.box(18, -5, 43, 11, 10, 3, iron, material: .metal)
        stack.box(20, -4, 46, 8, 8, 10, 0x48434A, material: .glass)
        stack.box(21, -5, 55, 11, 11, 3, iron, material: .metal)
        return stack
    }

    static func lantern(emission: UInt8, blackedOut: Bool = false) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.streetLamp
        let w = size.lengthTexels, d = size.widthTexels
        let glass = lanternGlassZ, glassH = lanternGlassHeight
        let roof = glass + glassH
        stack.box(-6, -6, 0, 12, 12, 2, 0x777079, material: .stone)
        stack.box(-4, -4, 2, 8, 8, 3, iron, material: .metal)
        stack.box(-3, -3, 5, 6, 6, 7, ironEdge, material: .metal)
        stack.box(-2, -2, 12, 4, 4, glass - 21, iron, material: .metal)
        stack.box(1, -1, 16, 1, 2, glass - 29, ironEdge, material: .metal)
        stack.box(-3, -3, glass - 10, 6, 6, 3, brass, material: .metal)
        stack.box(-4, -4, glass - 7, 8, 8, 3, iron, material: .metal)
        stack.box(-5, -5, glass - 4, 10, 10, 2, brass, material: .metal)
        stack.box(-7, -7, glass - 2, 14, 14, 2, iron, material: .metal)
        stack.box(-6, -6, glass, 12, 12, glassH, blackedOut ? 0x494950 : 0xD28E50, material: .glass, emission: emission / 2)
        for rib in [-7, 5] {
            stack.box(rib, -7, glass, 2, 2, glassH, iron, material: .metal)
            stack.box(rib, 5, glass, 2, 2, glassH, iron, material: .metal)
        }
        let pane = blackedOut ? 0x575759 : lanternLightColor
        stack.box(-3, 6, glass + 2, 6, 1, glassH - 4, pane, material: .glass, emission: emission)
        stack.box(6, -3, glass + 2, 1, 6, glassH - 4, pane, material: .glass, emission: emission)
        stack.box(-w / 2, -d / 2, roof, w, d, 2, ironEdge, material: .metal)
        stack.box(-6, -6, roof + 2, 12, 12, 2, iron, material: .slate)
        stack.box(-4, -4, roof + 4, 8, 8, 2, iron, material: .slate)
        stack.box(-3, -3, roof + 6, 6, 6, 2, ironEdge, material: .metal)
        stack.box(-1, -1, roof + 8, 2, 2, 2, brass, material: .metal)
        return stack
    }

    static func bench() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let (w, d, h) = CityScale.Prop.bench.dimensions
        let x = -w / 2, y = -d / 2
        let seat = CityScale.benchSeatHeightTexels
        for end in [x + 3, x + w - 6] {
            stack.box(end, y, 0, 3, 3, 1, ironEdge, material: .metal)
            stack.box(end, y + d - 3, 0, 3, 3, 1, ironEdge, material: .metal)
            stack.box(end, y + 1, 1, 3, 2, seat - 3, iron, material: .metal)
            stack.box(end, y + d - 2, 1, 3, 2, h - 2, iron, material: .metal)
            stack.box(end, y + 1, seat - 3, 3, d - 2, 1, iron, material: .metal)
            stack.box(end, y + 1, seat, 2, 2, 4, iron, material: .metal)
            stack.box(end, y + 1, seat + 3, 2, d - 2, 1, ironEdge, material: .metal)
        }
        for slat in 0..<3 { stack.box(x, y + slat * 3, seat - 2, w, 2, 2, slat == 0 ? woodEdge : wood, material: .wood) }
        stack.box(x, y + d - 3, h - 6, w, 2, 2, wood, material: .wood)
        stack.box(x, y + d - 2, h - 2, w, 2, 2, woodEdge, material: .wood)
        return stack
    }

    static func planter(variant: Int, wilted: Bool = false) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.planter
        let w = size.lengthTexels, d = size.widthTexels
        let x = -w / 2, y = -d / 2
        let soil = size.heightTexels - 6
        stack.box(x + 3, y + 3, 0, w - 6, d - 6, 2, 0x774F40, material: .stone)
        stack.box(x + 2, y + 2, 2, w - 4, d - 4, soil - 4, 0xB37957, material: .stone)
        stack.box(x, y, soil - 2, w, d, 1, 0x875749, material: .stone)
        stack.box(x, y, soil - 1, w, d, 1, 0xCF9774, material: .stone)
        stack.box(x + 2, y + 2, soil, w - 4, d - 4, 1, 0x554537)
        for (i, center) in [(-4, -2), (0, 1), (3, -3), (2, 4)].enumerated() {
            let (x, y) = center
            if wilted {
                let lean = i.isMultiple(of: 2) ? 2 : -2
                stack.box(x, y, soil + 1, 2, 2, 2, 0x786849, material: .foliage)
                stack.box(x + lean - 1, y, soil + 2, 3, 2, 1, 0x967B50, material: .foliage)
                continue
            }
            let height = 2 + (variant + i) % 4
            stack.box(x - 1, y - 1, soil, 3, 3, height, 0x577847, material: .foliage)
            stack.box(x - 2, y - 2, soil + height / 2, 4, 4, 2, 0x749456, material: .foliage)
            stack.box(x, y, soil + height, 2, 2, 1, i == variant ? 0xDB9A9E : 0x8EA269, material: .foliage)
        }
        return stack
    }

    static func hydrant() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let (w, d, h) = CityScale.Prop.hydrant.dimensions
        let red: UInt32 = 0xB65B4B, cap: UInt32 = 0xD08065
        stack.box(-w / 2, -d / 2, 0, w, d, 2, 0x79473F, material: .metal)
        stack.box(-3, -3, 2, 6, 6, h - 5, red, material: .metal)
        stack.box(-4, -4, h - 4, 8, 8, 2, cap, material: .metal)
        stack.box(-3, -3, h - 2, 6, 6, 1, red, material: .metal)
        stack.box(-1, -1, h - 1, 2, 2, 1, brass, material: .metal)
        for (offset, span, color) in [(2, 2, red), (4, 1, cap)] {
            stack.box(offset, -2, 4, span, 4, 3, color, material: .metal)
            stack.box(-2, offset, 4, 4, span, 3, color, material: .metal)
        }
        return stack
    }

    // MARK: Traffic control

    static let signalFootTexels = 6
    static let signalMastTopTexels = 82
    static let signalArmZTexels = 76
    static let signalHousingWidthTexels = 7
    static let signalHousingBottomTexels = 56
    private static let signalLensZ = [70, 64, 58]
    static var signalLightHeight: Float { Float(CityScale.world(signalLensZ[1] + 2)) }
    static let stopFootTexels = 4
    static let stopSignTopTexels = 40
    static let stopFaceTexels = 13

    static func signalColor(_ aspect: CityTrafficControl.Aspect) -> UInt32 {
        switch aspect {
        case .green: 0x3EE07A
        case .yellow: 0xFFB43A
        case .red: 0xFF3B30
        }
    }

    static func signalMast() -> CityVoxelStack {
        var stack = CityVoxelStack()
        addSignalMast(&stack)
        return stack
    }

    private static func addSignalMast(_ stack: inout CityVoxelStack) {
        let foot = signalFootTexels, top = signalMastTopTexels
        stack.box(-foot / 2, -foot / 2, 0, foot, foot, 3, 0x86828B, material: .stone)
        stack.box(-2, -2, 3, 4, 4, top - 3, iron, material: .metal)
        stack.box(1, -2, 6, 1, 1, top - 9, ironEdge, material: .metal)
        stack.box(-2, -2, top - 9, 4, 4, 1, ironEdge, material: .metal)
        stack.box(-2, -2, top, 4, 4, 1, ironEdge, material: .metal)
    }

    static func signalArm(armTexels: Int, aspect: CityTrafficControl.Aspect) -> CityVoxelStack {
        var stack = CityVoxelStack()
        addSignalArm(&stack, armTexels: armTexels, aspect: aspect)
        return stack
    }

    private static func addSignalArm(_ stack: inout CityVoxelStack, armTexels: Int, aspect: CityTrafficControl.Aspect) {
        let armZ = signalArmZTexels
        stack.box(2, -1, armZ, armTexels - 2, 2, 2, iron, material: .metal)
        stack.box(2, -1, armZ + 2, armTexels - 4, 1, 1, ironEdge, material: .metal)
        for step in 0..<6 { stack.box(2 + step * 2, -1, armZ - 6 + step, 2, 2, 1, iron, material: .metal) }
        let w = signalHousingWidthTexels
        let x0 = armTexels - w
        let bottom = signalHousingBottomTexels
        let height = armZ - bottom
        stack.box(x0 + 3, -1, armZ - 1, 1, 2, 1, ironEdge, material: .metal)
        let plateX = x0 - 2, plateW = w + 4, plateZ = bottom - 2, plateH = height + 3
        let rim: UInt32 = 0xE3C04B
        stack.box(plateX, -1, plateZ, plateW, 1, plateH, 0x1D1F23, material: .metal)
        for z in [plateZ, plateZ + plateH - 1] { stack.box(plateX, -2, z, plateW, 1, 1, rim) }
        for x in [plateX, plateX + plateW - 1] { stack.box(x, -2, plateZ + 1, 1, 1, plateH - 2, rim) }
        stack.box(x0, -4, bottom, w, 5, height, 0x2A2C31, material: .metal)
        let lit: [CityTrafficControl.Aspect] = [.red, .yellow, .green]
        let dark: [UInt32] = [0x4A2321, 0x4A3A1D, 0x1E3A2B]
        for (index, z) in signalLensZ.enumerated() {
            let on = lit[index] == aspect
            stack.box(x0 + 1, -5, z, w - 2, 1, 5, on ? signalColor(aspect) : dark[index], material: .glass, emission: on ? 255 : 0)
            stack.box(x0 + 1, -7, z + 5, w - 2, 2, 1, 0x232529, material: .metal)
        }
    }

    static func signalSilhouette(armTexels: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        addSignalMast(&stack)
        addSignalArm(&stack, armTexels: armTexels, aspect: .red)
        return stack
    }

    static func stopSign() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let foot = stopFootTexels, top = stopSignTopTexels, size = stopFaceTexels
        let steel: UInt32 = 0x9EA4AA
        stack.box(-foot / 2, -foot / 2, 0, foot, foot, 1, 0x6F7177, material: .metal)
        stack.box(-1, -1, 1, 2, 2, top - 4, steel, material: .metal)
        let x0 = -size / 2, z0 = top - size
        let cut = 4
        func octagon(y: Int, inset: Int, color: UInt32, material: CityVoxelMaterial = .matte) {
            let span = size - 2 * inset
            for row in 0..<span {
                let corner = max(0, cut - inset - row, row - (span - 1 - (cut - inset)))
                stack.box(x0 + inset + corner, y, z0 + inset + row, span - 2 * corner, 1, 1, color, material: material)
            }
        }
        octagon(y: -2, inset: 0, color: 0x8E9399, material: .metal)
        octagon(y: -3, inset: 0, color: 0xF2EEE6)
        octagon(y: -4, inset: 1, color: 0xC41E2A)
        octagon(y: -1, inset: 0, color: 0xF2EEE6)
        octagon(y: 0, inset: 1, color: 0xC41E2A)
        let legend = ["##.##.##.##", "#....#.#.##", "##..#.##.#."]
        let width = legend[0].count
        for (row, line) in legend.enumerated() {
            for (column, mark) in line.enumerated() where mark == "#" {
                stack.box(x0 + 1 + column, -5, z0 + 7 - row, 1, 1, 1, 0xF2EEE6)
                stack.box(x0 + width - column, 1, z0 + 7 - row, 1, 1, 1, 0xF2EEE6)
            }
        }
        return stack
    }

    static func mailbox() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let (w, d, h) = CityScale.Prop.mailbox.dimensions
        let x = -w / 2, y = -d / 2
        let body = h - 8, front = x + w - 2, side = y + d - 1
        stack.box(-1, -1, 0, 3, 3, body, iron, material: .metal)
        stack.box(x, y, body, w - 2, d - 1, 4, 0x537983, material: .metal)
        stack.box(x, y + 1, body + 4, w - 2, d - 3, 1, 0x7298A0, material: .metal)
        stack.box(x, y + 2, body + 5, w - 2, d - 5, 1, 0x7298A0, material: .metal)
        stack.box(front, y + 1, body, 1, d - 3, 4, 0x41606C, material: .metal)
        stack.box(front + 1, -2, body + 2, 1, 4, 1, 0xA4BBC0, material: .metal)
        stack.box(front - 3, side, body + 2, 1, 1, 6, 0xDFA07C, material: .metal)
        stack.box(front - 3, side, h - 1, 4, 1, 1, 0xCE6E5B, material: .metal)
        return stack
    }

    static func loadingPallet() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.loadingPallet
        let w = size.lengthTexels, d = size.widthTexels
        let x = -w / 2, y = -d / 2
        for runner in [y + 2, y + d - 5] { stack.box(x, runner, 0, w, 3, 2, endGrain, material: .wood) }
        for slat in stride(from: x, to: x + w, by: 6) { stack.box(slat, y, 2, min(5, x + w - slat), d, 2, wood, material: .wood) }
        let upper = size.heightTexels - 7
        crate(&stack, x: -9, y: -7, z: 4, w: 18, d: 15, h: upper - 4)
        crate(&stack, x: -4, y: -7, z: upper, w: 10, d: 9, h: 5)
        return stack
    }

    private static func crate(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, w: Int, d: Int, h: Int) {
        stack.box(x, y, z, w, d, h, wood, material: .wood)
        for seam in stride(from: y + 4, to: y + d, by: 4) { stack.box(x + 1, seam, z + h, w - 2, 1, 1, endGrain, material: .wood) }
        for edge in [x, x + w - 2] { stack.box(edge, y - 1, z, 2, d + 2, h + 2, woodEdge, material: .wood) }
        stack.box(x + 2, y + d, z, w - 4, 1, 2, endGrain, material: .wood)
        stack.box(x + 2, y + d, z + h - 2, w - 4, 1, 2, woodEdge, material: .wood)
        stack.box(x + w / 2 - 2, y + d, z + 3, 4, 1, 3, 0xDECCA2)
    }

    static func serverRack() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let (w, d, h) = CityScale.Prop.serverRack.dimensions
        let x = -w / 2, y = -d / 2
        let front = y + d - 3, housing = h - 5
        stack.box(x + 1, y + 2, 0, w - 2, d - 4, 3, iron, material: .metal)
        stack.box(x + 1, y + 2, 3, w - 2, d - 5, housing, 0x575661, material: .metal)
        stack.box(x, y, h - 2, w, d - 1, 2, ironEdge, material: .metal)
        stack.box(x + 1, front, 3, w - 2, 1, housing, 0x2E303A, material: .metal)
        for side in [x + 1, x + w - 3] { stack.box(side, front + 1, 3, 2, 1, housing, ironEdge, material: .metal) }
        for z in stride(from: 5, to: h - 4, by: 5) {
            stack.box(x + 4, front + 1, z, w - 8, 1, 3, 0x646570, material: .metal)
            stack.box(-4, front + 2, z + 1, 5, 1, 1, 0x333640, material: .metal)
            stack.box(3, front + 2, z + 1, 2, 1, 1, 0x556665, material: .glass)
        }
        stack.box(x + w - 1, -6, 7, 1, 2, 18, 0x3D3E49, material: .metal)
        stack.box(x + w - 1, -2, 7, 1, 2, 18, 0x3D3E49, material: .metal)
        return stack
    }

    static func plotPodium(width: Int, depth: Int, height: Int, ruined: Bool, detailed: Bool) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let top = height - 1
        stack.box(1, 1, 0, width - 2, depth - 2, top, ruined ? 0x6E6467 : 0x847E79, material: .stone)
        stack.box(0, 0, top, width, depth, 1, ruined ? 0xA39887 : 0xC5B99F, material: .stone)
        guard !ruined else { return stack }

        let margin = CityScale.texels(0.25), joint = CityScale.texels(0.10)
        let rim: UInt32 = 0xB0A48D, seam: UInt32 = 0xBDB199
        for x in [margin, width - margin - joint] { stack.box(x, margin, top, joint, depth - 2 * margin, 1, rim, material: .stone) }
        for y in [margin, depth - margin - joint] { stack.box(margin, y, top, width - 2 * margin, joint, 1, rim, material: .stone) }
        if detailed {
            let span = CityScale.texels(3.2)
            let inset = margin + joint
            for x in stride(from: span, to: width - inset, by: span) {
                stack.box(x, inset, top, joint, depth - 2 * inset, 1, seam, material: .stone)
            }
            for y in stride(from: span, to: depth - inset, by: span) {
                stack.box(inset, y, top, width - 2 * inset, joint, 1, seam, material: .stone)
            }
        }
        return stack
    }

    static let islandTexelsPerUnit = CityScale.groundTexelsPerWorldUnit / CityScale.islandScale

    static func islandSpillY(depth: Int) -> Int { -(depth / 2) + depth * 42 / 100 }
    static func islandSpillHalfWidth(depth: Int) -> Int { max(4, depth / 23) }
    static let islandSpillReach: CGFloat = 1.5

    static func islandWaterfall(halfWidth: Int, drop: Int, phase: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let tones: [UInt32] = [0x5298B5, 0x84BFD1, 0xB0E0E7]
        let reach = Int((islandSpillReach * islandTexelsPerUnit).rounded())
        for y in stride(from: -halfWidth, to: halfWidth, by: 2) {
            let stream = (y + halfWidth) / 2
            for fall in stride(from: 0, to: drop, by: 5) {
                let height = min(5, drop - fall)
                let x = (reach - 1) * (fall + height) / drop
                let foam = ((fall / 5 - phase + stream * 3) & 3) == 0
                let color = foam ? 0xDDF6F5 : tones[stream % tones.count]
                stack.box(x, y, -fall - height, 2, 2, height, color, material: .glass, emission: foam ? 42 : 6)
            }
            let spray = (stream + phase) & 3
            stack.box(reach - 2, y, -drop, 3 + spray, 2, 2 + spray,
                      0xB7DEEC, material: .glass, emission: 22)
        }
        return stack
    }

    private static func rockDepth(_ width: Int, _ depth: Int) -> Int { max(60, min(width, depth) * 52 / 100) }

    private static let settledRockTexels = 21
    static let settledIslandDepth = CGFloat(settledRockTexels) / islandTexelsPerUnit

    nonisolated static func floatingIslandDepth(for plot: CityPlot) -> CGFloat {
        let w = Int((plot.w * islandTexelsPerUnit).rounded())
        let d = Int((plot.d * islandTexelsPerUnit).rounded())
        return CGFloat(rockDepth(w, d)) / islandTexelsPerUnit
    }

    struct IslandCrystal {
        let x, y, z: Int
        let blue: Bool
        let rank: Int

        func shardHeight(_ base: Int) -> Int { base * (100 + 16 * rank) / 100 }

        var glint: SIMD3<Int> { SIMD3(x + 1, y + 3, z - shardHeight(14) + 3) }
    }

    private struct IslandGrid {
        let width, depth, variant: Int
        let waterfall: Bool

        var cols: Int { max(1, width / 27) }
        var rows: Int { max(1, depth / 27) }

        func cell(col: Int, row: Int) -> (x: Int, y: Int, w: Int, d: Int, seed: Int, height: Int, inSpill: Bool) {
            let x0 = -width / 2, y0 = -depth / 2
            let x = x0 + width * col / cols, y = y0 + depth * row / rows
            let w = x0 + width * (col + 1) / cols - x, d = y0 + depth * (row + 1) / rows - y
            let seed = ((col * 47 + row * 137 + variant * 59 + 17) * 7919) % 1009
            let dx = abs(100 * (2 * col + 1) / (2 * cols) - 78)
            let dy = abs(100 * (2 * row + 1) / (2 * rows) - 77)
            let retreat = max(dx, dy) + (dx + dy) / 3
            let root = CityVoxelProps.rockDepth(width, depth)
            let height = min(root - 29, min(92, max(39, 112 - retreat - seed % 22)) * root / 100)
            let spillY = CityVoxelProps.islandSpillY(depth: depth)
            let channel = CityVoxelProps.islandSpillHalfWidth(depth: depth)
            let inSpill = waterfall && col == cols - 1 && y + d > spillY - channel && y < spillY + channel
            return (x, y, w, d, seed, height, inSpill)
        }

        func forEachCrystal(rank: Int, _ visit: (IslandCrystal) -> Void) {
            func cluster(_ col: Int, _ row: Int) {
                let c = cell(col: col, row: row)
                let nearX = col == cols - 1, nearY = row == rows - 1
                if (nearY && col == cols / 3) || (nearX && row == rows * 2 / 3 && !c.inSpill) {
                    visit(IslandCrystal(x: c.x + c.w / 2, y: c.y + c.d / 2, z: -c.height, blue: nearX, rank: rank))
                } else if rank >= 2, (nearY && col == cols * 2 / 3) || (nearX && row == rows / 3 && !c.inSpill) {
                    visit(IslandCrystal(x: c.x + c.w / 2, y: c.y + c.d / 2, z: -c.height, blue: !nearX, rank: rank - 1))
                }
            }
            cluster(cols / 3, rows - 1)
            if rank >= 2, cols / 3 != cols * 2 / 3 { cluster(cols * 2 / 3, rows - 1) }
            let lastColWasVisited = cols / 3 == cols - 1 || (rank >= 2 && cols * 2 / 3 == cols - 1)
            let near = rows * 2 / 3, far = rows / 3
            if near != rows - 1 || !lastColWasVisited { cluster(cols - 1, near) }
            if rank >= 2, far != near, far != rows - 1 || !lastColWasVisited { cluster(cols - 1, far) }
        }
    }

    static func forEachIslandCrystal(width: Int, depth: Int, variant: Int, waterfall: Bool, era: CityRuntimeEra,
                                     _ visit: (IslandCrystal) -> Void) {
        IslandGrid(width: width, depth: depth, variant: variant, waterfall: waterfall).forEachCrystal(rank: era.rawValue, visit)
    }

    /// The settled rock is a shallow talus fan. Grass and limestone slump
    /// into lower, broken terraces instead of stopping at a hard coping line.
    static func settledIsland(width: Int, depth: Int, variant: Int, archetype: CivicArchetype) -> CityVoxelStack {
        var stack = CityVoxelStack(silhouetteInk: false)
        let x0 = -width / 2, y0 = -depth / 2
        let bottom = -settledRockTexels
        let density = islandTexelsPerUnit
        let supports = (archetype.halls.map(\.footprint) + [archetype.silo.footprint]).map {
            CGRect(x: CGFloat(x0) + $0.minX * density, y: CGFloat(y0) + $0.minY * density,
                   width: $0.width * density, height: $0.height * density).insetBy(dx: -2, dy: -2)
        }
        let cols = max(1, width / 8), rows = max(1, depth / 8)
        for row in 0..<rows {
            let y = y0 + depth * row / rows
            let d = y0 + depth * (row + 1) / rows - y
            let v = CGFloat(2 * row + 1) / CGFloat(rows) - 1
            for col in 0..<cols {
                let x = x0 + width * col / cols
                let w = x0 + width * (col + 1) / cols - x
                let u = CGFloat(2 * col + 1) / CGFloat(cols) - 1
                let hash = ((col * 1777 + row * 113 + variant * 293) ^ (row * col * 157)) & 2047
                let chip = CGFloat(hash % 11 - 5) * 0.012
                let lobe = 0.073 * sin(v * 14 + CGFloat(variant)) + 0.061 * sin(u * 12.6 - v * 6.8)
                let edge = max(abs(u), abs(v)) + 0.20 * min(u * u, v * v) + lobe + chip
                let bound = CGRect(x: x, y: y, width: w, height: d)
                let foundation = supports.contains { $0.intersects(bound) }
                guard edge < 1.09 || foundation else { continue }
                let cap = foundation || edge < 0.74 ? 0 : edge < 0.87 ? -5 : edge < 0.98 ? -11 : -16
                let soil: UInt32 = hash % 5 == 0 ? 0x93937A : 0x7C8069
                stack.box(x, y, bottom, w, d, cap - bottom, soil, material: .stone)
                let dusty = hash % 16 < 4 || (edge > 0.90 && hash % 3 == 0)
                let green = sin(u * 8.6 + v * 2.1) + sin(v * 10.4 - u)
                let tint: UInt32 = dusty ? (hash % 2 == 0 ? 0xA9A38A : 0x9A9C87)
                    : green > 0.2 ? 0x889752 : green > -0.74 ? 0x7A8851 : 0x707E4A
                stack.box(x, y, cap - 2, w, d, 2, tint, material: dusty ? .stone : .foliage)
                guard !foundation else { continue }
                if hash % 10 < 3 {
                    let accent: UInt32 = dusty ? 0xBDB39A : 0x9CA861
                    stack.box(x + 1, y + 1, cap, max(2, w / 2), max(2, d / 2), 1, accent, material: dusty ? .stone : .foliage)
                }
                if edge > 0.62, hash % 13 < 4 {
                    CityVoxelRuins.rubbleChip(&stack, x: x + w / 2, y: y + d / 2, z: cap, seed: UInt32(hash))
                    if hash % 2 == 0 { CityVoxelRuins.tuft(&stack, x: x + w / 2 + 2, y: y + d / 2, z: cap, size: 7 + hash % 7) }
                }
                if (edge > 0.69 || green < -0.2) && !dusty && hash % 31 == 0 {
                    CityVoxelRuins.sapling(&stack, x: x + w / 2, y: y + d / 2, z: cap, size: 12 + hash % 11)
                }
            }
        }
        return stack
    }

    /// A suspended rock mass. Runtime builds brighter crystals, a taller
    /// machinery stack, and more spray from the spillway.
    static func floatingIsland(width: Int, depth: Int, variant: Int, waterfall: Bool, era: CityRuntimeEra) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let rank = era.rawValue
        let x0 = -width / 2, y0 = -depth / 2
        let x1 = x0 + width, y1 = y0 + depth
        let grid = IslandGrid(width: width, depth: depth, variant: variant, waterfall: waterfall)
        let spillY = islandSpillY(depth: depth)
        let channel = islandSpillHalfWidth(depth: depth)

        stack.box(x0 + 2, y0 + 2, -23, width - 4, depth - 4, 16, 0x393B4E, material: .slate)
        for row in 0..<grid.rows {
            for col in 0..<grid.cols {
                let (x, y, w, d, seed, height, inSpill) = grid.cell(col: col, row: row)
                let nearX = col == grid.cols - 1, nearY = row == grid.rows - 1
                let insetX = nearX ? (inSpill ? 5 : seed % 4) : 0
                let insetY = nearY ? seed / 5 % 4 : 0
                crag(&stack, x: x, y: y, w: w - insetX, d: d - insetY, height: height, seed: seed)
                if nearX && !inSpill && (row + variant) % 3 != 1 {
                    moss(&stack, x: x1 - insetX, y: y + d / 2, acrossX: false, seed: seed)
                }
                if nearY && (col + variant) % 3 != 2 { moss(&stack, x: x + w / 2, y: y1 - insetY, acrossX: true, seed: seed) }
            }
        }
        // Three overlapping stepped fractures make a broad, split rock root,
        // not a column. Its two lowest faces coincide with the landing bed.
        let bottom = rockDepth(width, depth)
        let cx = width / 5, cy = depth / 5
        crag(&stack, x: cx - width / 5, y: cy - depth / 6, w: width / 3, d: depth / 3, height: bottom, seed: 113 + variant * 23)
        crag(&stack, x: cx - width / 9, y: cy - depth / 10, w: width / 4, d: depth / 4, height: bottom - 6, seed: 179 + variant * 13)
        crag(&stack, x: cx - width / 4, y: cy, w: width / 4, d: depth / 5, height: bottom - 14, seed: 17 + variant * 37)
        grid.forEachCrystal(rank: rank) { crystal(&stack, cluster: $0) }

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
        for led in 0..<rank { stack.box(x0 + w, y0 + 2 + led * 2, housing - 2, 1, 1, 1, lamp, material: .glass, emission: 170) }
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
        if rank >= 3 { stack.box(mx - 3, my, housing + 2 + mast * 2 / 3, 8, 1, 1, 0x8C93A3, material: .metal) }
        stack.box(mx - 1, my - 1, housing + 2 + mast, 4, 4, 2, lamp, material: .glass, emission: UInt8(min(255, 120 + rank * 26)))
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

    private static func crystal(_ stack: inout CityVoxelStack, cluster: IslandCrystal) {
        let x = cluster.x, y = cluster.y, z = cluster.z, rank = cluster.rank
        let body: UInt32 = cluster.blue ? 0x67A7BE : 0x968ACD
        let glint: UInt32 = cluster.blue ? 0xACDFE3 : 0xD4C5F7
        let glow = UInt8(min(160, 64 + rank * 18)), shine = UInt8(min(220, 98 + rank * 24))
        var shards = [(0, 0, 14), (-4, 3, 7), (3, -3, 9)]
        if rank >= 3 { shards += [(5, 3, 6), (-3, -4, 8)] }
        for (dx, dy, base) in shards {
            let h = cluster.shardHeight(base)
            stack.box(x + dx - 2, y + dy - 2, z - h, 5, 5, h + 4, body, material: .glass, emission: glow)
            stack.box(x + dx, y + dy + 2, z - h, 2, 1, h, glint, material: .glass, emission: shine)
            stack.box(x + dx - 1, y + dy - 1, z - h - 3, 3, 3, 3, body, material: .glass, emission: glow &+ 10)
        }
    }

    // MARK: - Scheduler instruments

    static func vramTank(level: Int, pigment: UInt32, emission: UInt8) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let caseColor: UInt32 = 0x364650
        let trim: UInt32 = 0xA4B3A6
        for x in [-19, 11] { stack.box(x, -13, -12, 8, 26, 16, caseColor, material: .metal) }
        stack.box(-21, -15, 2, 42, 30, 5, caseColor, material: .metal)
        stack.box(-19, -13, 7, 38, 26, 25, 0x294351, material: .glass)
        let fill = level * 2
        if fill > 0 { stack.box(-19, -13, 7, 38, 26, fill, pigment, material: .glass, emission: emission) }
        // The contrasting meniscus and half-way marks stay readable down to
        // district scale, even when the current fill is only a few texels.
        if (1...11).contains(level) {
            stack.box(-19, -13, 7 + fill, 38, 26, 2, pigment, material: .glass, emission: UInt8(clamping: Int(emission) + 30))
        }
        for x in [-20, 17] { stack.box(x, -14, 7, 3, 28, 25, trim, material: .metal) }
        stack.box(-4, 13, 7, 3, 2, 24, caseColor, material: .metal)
        for z in stride(from: 10, through: 28, by: 6) { stack.box(-1, 13, z, z == 22 ? 7 : 4, 2, 2, trim, material: .metal) }
        stack.box(-21, -15, 31, 42, 30, 4, trim, material: .metal)
        stack.box(-17, -11, 35, 34, 22, 3, caseColor, material: .metal)
        stack.box(-7, -4, 38, 14, 8, 4, trim, material: .metal)
        return stack
    }

    static func ownJobPennant(phase: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let bronze: UInt32 = 0xBD9560
        stack.box(-6, -5, -8, 12, 10, 11, 0x454451, material: .metal)
        stack.box(-2, -2, 2, 4, 4, 50, bronze, material: .metal)
        stack.box(-3, -3, 50, 6, 6, 5, 0xF0CA72, material: .metal)
        for i in 0..<10 {
            let wave = sin(Double(phase - i) * .pi / 4)
            let y = Int((wave * Double(min(10, i * 2))).rounded())
            let z = 44 - i / 2 + Int((wave * 2).rounded())
            let height = 20 - i
            let fabric: UInt32 = i % 3 == 0 ? 0xDA7F25 : 0xEBA533
            stack.box(1 + i * 4, y, z - height, 5, 3, height, fabric)
            stack.box(1 + i * 4, y, z - 3, 5, 4, 3, 0xFFDB7C)
            if (2...6).contains(i) {
                let badge = 8 - abs(4 - i) * 3
                stack.box(1 + i * 4, y + 3, z - 9 - badge / 2, 5, 1, badge, 0xFFF3C5)
            }
        }
        return stack
    }

    static func releaseBeacon(emission: UInt8) -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-8, -8, -8, 16, 16, 10, 0x4A4E53, material: .metal)
        stack.box(-4, -4, 2, 8, 8, 17, 0x71797B, material: .metal)
        stack.box(-9, -9, 18, 18, 18, 5, 0x52433D, material: .metal)
        stack.box(-7, -7, 23, 14, 14, 11, 0xFFAA43, material: .glass, emission: emission)
        stack.box(-5, 7, 26, 10, 1, 4, 0xFFDE83, material: .glass, emission: emission)
        stack.box(7, -5, 26, 1, 10, 4, 0xFFDE83, material: .glass, emission: emission)
        for x in [-8, 6] { for y in [-8, 6] { stack.box(x, y, 22, 2, 2, 13, 0x725751, material: .metal) } }
        stack.box(-9, -9, 34, 18, 18, 3, 0x4A4E53, material: .metal)
        return stack
    }

    static func dispatchCrates() -> CityVoxelStack {
        var stack = CityVoxelStack()
        for y in [-12, 0, 10] { stack.box(-16, y, 0, 32, 4, 3, 0x6A5140, material: .wood) }
        for x in stride(from: -16, to: 16, by: 5) { stack.box(x, -13, 3, 4, 27, 3, 0xB18559, material: .wood) }
        packedCrate(&stack, x: -14, y: -11, z: 6, size: 17)
        packedCrate(&stack, x: 4, y: 0, z: 6, size: 11)
        packedCrate(&stack, x: -12, y: -7, z: 23, size: 10)
        return stack
    }

    static func packedCrate(_ stack: inout CityVoxelStack, x: Int, y: Int, z: Int, size: Int) {
        stack.box(x, y, z, size, size, size, 0xAE784A, material: .wood)
        for n in [1, size - 3] {
            stack.box(x, y + size, z + n, size, 1, 2, 0x714C39, material: .wood)
            stack.box(x + size, y, z + n, 1, size, 2, 0x714C39, material: .wood)
        }
        stack.box(x + size / 2 - 1, y, z + size, 3, size, 1, 0x3B8279, material: .metal)
        stack.box(x + size / 2 - 1, y + size, z, 3, 1, size, 0x3B8279, material: .metal)
        stack.box(x + 2, y + size + 1, z + size / 2 - 2, 4, 1, 4, 0xE9DBAE)
    }

    static func reservationStanchions() -> CityVoxelStack {
        var stack = CityVoxelStack()
        for x in [-11, 11] {
            stack.box(x - 4, -4, 0, 8, 8, 3, 0x3D3D45, material: .metal)
            stack.box(x - 2, -2, 3, 4, 4, 17, 0xEB8F35)
            stack.box(x - 2, -2, 10, 4, 4, 4, 0xFFF4D4)
            stack.box(x - 3, -3, 20, 6, 6, 2, 0xEB8F35)
        }
        for x in stride(from: -10, through: 10, by: 2) { stack.box(x, -1, 13 + abs(x) / 3, 3, 2, 2, 0xF4C75D, material: .wood) }
        return stack
    }

    static func chasmBounce(width: Int, depth: Int, night: Double) -> [CityPixelLight] {
        let w = Float(width), d = Float(depth), drop = Float(rockDepth(width, depth))
        let intensity = 0.15 + 0.39 * Float(night)
        return [
            CityPixelLight(position: SIMD3(w * 0.61, d * 0.17, -drop * 0.77), color: 0x8ACDE9,
                           radius: drop * 0.88, intensity: intensity),
            CityPixelLight(position: SIMD3(-w * 0.15, d * 0.62, -drop * 0.61), color: 0xB9A6F5,
                           radius: drop * 0.84, intensity: intensity * 0.8),
        ]
    }
}

extension CityVoxelProps {
    // MARK: Picnic

    static func picnicBlanket() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.picnicBlanket
        let w = size.lengthTexels, d = size.widthTexels
        let x0 = -w / 2, y0 = -d / 2
        let check = 5
        let tones: [UInt32] = [0xC4474A, 0xE59A92, 0xF4E6D2]
        for i in 0..<(w / check) {
            for j in 0..<(d / check) {
                let tone = tones[(i & 1) + (j & 1)]
                stack.box(x0 + i * check, y0 + j * check, 0, check, check, 1, tone)
            }
        }
        stack.box(x0, y0 + d - 1, 0, w, 1, 1, 0xA9393D)
        stack.box(x0 + w - 1, y0, 0, 1, d, 1, 0xA9393D)
        for (px, py, snack) in [(-12, 6, UInt32(0xD7A04A)), (8, -10, UInt32(0x7FAF5A))] {
            stack.box(px - 3, py - 3, 1, 6, 6, 1, 0xF7F2E6, material: .stone)
            stack.box(px - 3, py + 2, 1, 6, 1, 1, 0xD9D2C2, material: .stone)
            stack.box(px - 1, py - 1, 1, 2, 2, 1, snack)
        }
        return stack
    }

    static func picnicBasket() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let (w, d, h) = CityScale.Prop.picnicBasket.dimensions
        let x0 = -w / 2, y0 = -d / 2
        let body = h - 3
        for z in 0..<body { stack.box(x0, y0, z, w, d, 1, z & 1 == 0 ? 0xB98A4E : 0x9A6B3A, material: .wood) }
        stack.box(x0, y0, body, w, d, 1, 0xC79A5C, material: .wood)
        stack.box(x0 + 2, y0 + 1, body, 4, d - 2, 1, 0xC4474A)
        stack.box(x0 + 1, -1, body + 1, 1, 2, 2, 0x7C5530, material: .wood)
        stack.box(x0 + w - 2, -1, body + 1, 1, 2, 2, 0x7C5530, material: .wood)
        stack.box(x0 + 1, -1, h - 1, w - 2, 2, 1, 0x8E6338, material: .wood)
        return stack
    }

    // MARK: Kite

    static let kiteTailTexels = 16

    /// Diamond kite in the local X–Z plane over a fluttering three-bow tail.
    /// Drawn at angle 14, local X runs across the screen and the sail faces
    /// the camera. The stamp origin is the tail's lowest point.
    static func kite(frame: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.kite
        let half = size.lengthTexels / 2, rows = size.heightTexels
        let base = kiteTailTexels
        let spar = rows - 5
        for row in 0..<rows {
            let reach = min(half, row < rows / 2 ? row + 1 : rows - row)
            let z = base + row
            let upper = row >= rows / 2
            if row == spar {
                stack.box(-reach, -1, z, 2 * reach, 2, 1, 0x5B3A28, material: .wood)
                continue
            }
            stack.box(-reach, -1, z, reach, 2, 1, upper ? 0xD84A3F : 0xF2C14E)
            stack.box(1, -1, z, reach - 1, 2, 1, upper ? 0xF2C14E : 0xD84A3F)
            stack.box(0, -1, z, 1, 2, 1, 0x5B3A28, material: .wood)
        }
        let phase = Double(frame & 3) * .pi / 2
        for row in 0..<base {
            let sway = Int((2.2 * sin(Double(base - row) * 0.42 + phase) * Double(base - row) / Double(base)).rounded())
            stack.box(sway, 0, row, 1, 1, 1, 0x3E3A45)
            if row == 3 || row == 8 || row == 13 {
                let bow: UInt32 = row == 8 ? 0x5E9FD6 : 0xE0605A
                stack.box(sway - 2, 0, row, 2, 1, 1, bow)
                stack.box(sway + 1, 0, row, 2, 1, 1, bow)
            }
        }
        return stack
    }

    // MARK: Ball

    static func playBall() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let r = CityScale.Prop.playBall.lengthTexels / 2
        stack.box(-r + 1, -r + 1, 0, 2 * r - 2, 2 * r - 2, 1, 0xC23B37)
        stack.box(-r, -r + 1, 1, 2 * r, 2 * r - 2, 2 * r - 2, 0xE2544A)
        stack.box(-r + 1, -r, 1, 2 * r - 2, 2 * r, 2 * r - 2, 0xE2544A)
        stack.box(-r + 1, -r, 2, 2 * r - 2, 2 * r, 1, 0xF6F0E2)
        stack.box(-r, -r + 1, 2, 2 * r, 2 * r - 2, 1, 0xF6F0E2)
        stack.box(-r + 1, -r + 1, 2 * r - 1, 2 * r - 2, 2 * r - 2, 1, 0xF6E06A)
        return stack
    }

    // MARK: Gardening

    static func gardenBed() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let (w, d, h) = CityScale.Prop.gardenBed.dimensions
        let x0 = -w / 2, y0 = -d / 2
        let board: UInt32 = 0x8A5A38, boardLit: UInt32 = 0xA9744A
        let wall = h - 3
        stack.box(x0 + 2, y0 + 2, 0, w - 4, d - 4, wall - 1, 0x4A3326)
        stack.box(x0, y0, 0, w, 2, wall, board, material: .wood)
        stack.box(x0, y0 + 2, 0, 2, d - 4, wall, board, material: .wood)
        stack.box(x0 + w - 2, y0 + 2, 0, 2, d - 4, wall, boardLit, material: .wood)
        stack.box(x0, y0 + d - 2, 0, w, 2, wall, boardLit, material: .wood)
        stack.box(x0, y0 + d - 2, wall / 2, w, 2, 1, board, material: .wood)
        stack.box(x0 + w - 2, y0 + 2, wall / 2, 2, d - 4, 1, board, material: .wood)
        let soil = wall - 1
        for (lx, ly) in [(-10, -3), (-5, 1), (0, -3), (5, 1)] {
            stack.box(lx - 1, ly - 1, soil, 3, 3, 1, 0x5C8C3E, material: .foliage)
            stack.box(lx - 1, ly, soil + 1, 3, 2, 1, 0x86B450, material: .foliage)
        }
        stack.box(9, -4, soil, 2, 2, h - soil - 1, 0x4F7A34, material: .foliage)
        stack.box(8, -5, soil + 2, 4, 3, 1, 0x63913F, material: .foliage)
        stack.box(11, -3, soil + 1, 1, 1, 1, 0xD9402F)
        stack.box(8, -4, h - 1, 2, 1, 1, 0xE0472F)
        for mx in [3, 8] {
            stack.box(mx, 3, soil, 2, 2, 1, 0x5A8A3A, material: .foliage)
            stack.box(mx, 3, soil + 1, 2, 2, 1, 0xF2A13A)
        }
        return stack
    }

    static func wateringCan() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.wateringCan
        let half = size.lengthTexels / 2, side = size.widthTexels / 2, h = size.heightTexels
        let zinc: UInt32 = 0x8C9BA4, zincLit: UInt32 = 0xB3C0C7
        stack.box(-half + 1, -side, 0, 5, 2 * side, h - 2, zinc, material: .metal)
        stack.box(-half + 1, -side, h - 3, 5, 2 * side, 1, zincLit, material: .metal)
        stack.box(-half, -1, 1, 1, 2, h - 2, 0x6F7C85, material: .metal)
        stack.box(-half, -1, h - 1, 4, 2, 1, 0x6F7C85, material: .metal)
        stack.box(half - 2, 0, 2, 1, 1, 2, zinc, material: .metal)
        stack.box(half - 1, 0, 3, 1, 1, 2, zinc, material: .metal)
        stack.box(half - 1, -1, h - 1, 1, 2, 1, zincLit, material: .metal)
        return stack
    }

    // MARK: Café

    static func bistroTable(candle: UInt8 = 0) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.bistroTable
        let r = size.lengthTexels / 2, h = size.heightTexels
        let top = h - 1
        stack.box(-4, -1, 0, 8, 2, 1, iron, material: .metal)
        stack.box(-1, -4, 0, 2, 8, 1, iron, material: .metal)
        stack.box(-1, -1, 1, 2, 2, top - 2, ironEdge, material: .metal)
        for row in -r..<r {
            let centre = Double(row) + 0.5
            let reach = Int((Double(r * r) - centre * centre).squareRoot().rounded())
            guard reach > 0 else { continue }
            stack.box(-reach, row, top - 2, 2 * reach, 1, 1, endGrain, material: .wood)
            stack.box(-reach, row, top - 1, 2 * reach, 1, 1, row & 1 == 0 ? wood : woodEdge, material: .wood)
        }
        for (cx, cy) in [(-4, 1), (3, -3)] {
            stack.box(cx, cy, top, 2, 2, 1, 0xF3EEE4, material: .stone)
            stack.box(cx, cy, top, 1, 1, 1, 0x6B4630)
        }
        if candle > 0 { stack.box(0, 2, top, 1, 1, 1, 0xFFD27A, material: .glass, emission: candle) }
        return stack
    }

    static func bistroChairSeat() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let half = CityScale.Prop.bistroChair.widthTexels / 2
        let seat = CityScale.bistroChairSeatHeightTexels
        for (lx, ly) in [(-3, -half), (1, -half), (-3, half - 1), (1, half - 1)] {
            stack.box(lx, ly, 0, 1, 1, seat - 1, iron, material: .metal)
        }
        stack.box(-3, -half, seat - 1, 5, 2 * half, 1, 0xB65B4B, material: .wood)
        return stack
    }

    static func bistroChairBack() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.bistroChair
        let half = size.widthTexels / 2, h = size.heightTexels
        let back = -size.lengthTexels / 2
        stack.box(back, -half, 0, 1, 1, h, iron, material: .metal)
        stack.box(back, half - 1, 0, 1, 1, h, iron, material: .metal)
        stack.box(back, -half, h - 4, 1, 2 * half, 3, 0xB65B4B, material: .wood)
        stack.box(back, -half, h - 1, 1, 2 * half, 1, 0xCF7A63, material: .wood)
        return stack
    }
}

extension CityVoxelProps {
    static let fountainFrames = 4

    /// Fills one octagonal layer (apothem `outer`) minus an optional
    /// octagonal hole (apothem `inner`), in two-texel rows.
    private static func octagon(_ stack: inout CityVoxelStack, outer: Int, inner: Int = 0, z: Int, h: Int,
                                color: (Int) -> UInt32, material: CityVoxelMaterial = .stone, emission: UInt8 = 0) {
        let diagonal = CGFloat(2).squareRoot()
        let outerCut = Int(CGFloat(outer) * diagonal), innerCut = Int(CGFloat(inner) * diagonal)
        for y in stride(from: -outer, to: outer, by: 2) {
            let rowH = min(2, outer - y)
            let center = abs(y >= 0 ? y + rowH : y)
            let far = min(outer, outerCut - center)
            guard far > 0 else { continue }
            let hole = center < inner ? min(inner, innerCut - center) : 0
            stack.box(-far, y, z, hole > 0 ? far - hole : 2 * far, rowH, h,
                      color(y), material: material, emission: emission)
            if hole > 0 { stack.box(hole, y, z, far - hole, rowH, h, color(y + 1), material: material, emission: emission) }
        }
    }

    static func fountain(frame: Int, glow: UInt8 = 0, pressure: Int = 2, waterOn: Bool = true) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.fountain
        let a = size.lengthTexels / 2, h = size.heightTexels
        let stone: UInt32 = 0xBFB29C, stoneLit: UInt32 = 0xD8CCB5, stoneDeep: UInt32 = 0x9C907E
        octagon(&stack, outer: a, z: 0, h: 2, color: { _ in stoneDeep })
        octagon(&stack, outer: a - 2, inner: a - 8, z: 2, h: 5, color: { y in (y / 6) & 1 == 0 ? stone : 0xB0A38D })
        octagon(&stack, outer: a - 1, inner: a - 8, z: 7, h: 1, color: { _ in stoneLit })
        octagon(&stack, outer: a - 8, z: 2, h: 4, color: { y in (y / 4) & 1 == 0 ? 0x5FA9CC : 0x6DB7D6 },
                material: .glass, emission: glow / 3)
        octagon(&stack, outer: 7, z: 6, h: 10, color: { y in y < 0 ? stoneDeep : stone })
        octagon(&stack, outer: 17, inner: 13, z: 16, h: 3, color: { _ in stone })
        octagon(&stack, outer: 17, inner: 13, z: 19, h: 1, color: { _ in stoneLit })
        octagon(&stack, outer: 13, z: 16, h: 2, color: { _ in 0x6DB7D6 }, material: .glass, emission: glow / 3)
        octagon(&stack, outer: 4, z: 18, h: 4, color: { _ in stone })
        octagon(&stack, outer: 2, z: 22, h: 3, color: { _ in brass }, material: .metal)
        let lamp = Int(CGFloat(a - 4) * 0.70)
        for (sx, sy) in [(-1, -1), (1, -1), (-1, 1), (1, 1)] {
            stack.box(sx * lamp - 1, sy * lamp - 1, 8, 2, 2, 2, brass, material: .metal)
            stack.box(sx * lamp - 1, sy * lamp - 1, 10, 2, 2, 2, 0xFFD38A, material: .glass, emission: glow)
        }
        guard waterOn else { return stack }
        let jetHeight = h - (2 - pressure) * (h - 26) / 3
        stack.box(-1, -1, 25, pressure > 0 ? 2 : 1, pressure > 0 ? 2 : 1,
                  jetHeight - 25, 0xD6EEF8, material: .glass, emission: 24)
        let f = frame % fountainFrames
        let drops = 2 + pressure * 2
        for k in 0..<drops {
            let angle = (Double(k) + Double(f) * 0.25) * 2 * .pi / Double(drops)
            let (c, s) = (cos(angle), sin(angle))
            stack.box(Int((c * 9).rounded()), Int((s * 9).rounded()), min(jetHeight - 1, 24 + (k + f) % 3), 1, 1, 1,
                      0xF2FBFF, material: .glass, emission: 36)
            stack.box(Int((c * 19).rounded()), Int((s * 19).rounded()), 12 + (k + f) % 4, 1, 1, 1,
                      0xE4F5FD, material: .glass, emission: 30)
            stack.box(Int((c * 30).rounded()), Int((s * 30).rounded()), 6, 1, 1, 1,
                      0xF6FCFF, material: .glass, emission: 20)
        }
        return stack
    }

    static let fountainLightHeight: CGFloat = 0.45
    static let fountainLightColor: UInt32 = 0xFFC27A

    static func vendorCart(frame: Int, lantern: UInt8 = 0, bounce: Int = 0) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.cart
        let half = size.lengthTexels / 2, side = size.widthTexels / 2, h = size.heightTexels
        let paint: UInt32 = 0x4F8C88, paintLit: UInt32 = 0x68A6A0, trim: UInt32 = 0xEADBC2
        for wy in [-13, 11] {
            for z in 0..<14 {
                let dz = Double(z) - 6.5
                let reach = Int((49 - dz * dz).squareRoot().rounded())
                guard reach > 0 else { continue }
                stack.box(-6 - reach, wy, z, 2 * reach, 2, 1, 0x3A3230, material: .metal)
                let inner = Int(max(0, 25 - dz * dz).squareRoot().rounded())
                for x in -inner..<inner {
                    let dx = Double(x) + 0.5
                    let spoke = abs(dx) < 1 || abs(dz) < 1 || abs(abs(dx) - abs(dz)) < 0.8
                    stack.box(-6 + x, wy + (wy > 0 ? 1 : 0), z, 1, 1, 1, spoke ? woodEdge : 0x4A3A30, material: .wood)
                }
            }
            stack.box(-7, wy + (wy > 0 ? 1 : 0), 6, 2, 1, 2, brass, material: .metal)
        }
        stack.box(-18, -11, 8, 36, 22, 16, paint, material: .wood)
        stack.box(-18, 10, 8, 36, 1, 16, paintLit, material: .wood)
        stack.box(-18, -11, 8, 36, 22, 2, 0x3E6C69, material: .wood)
        stack.box(-11, 11, 13, 22, 1, 8, trim, material: .wood)
        stack.box(-3, 11, 15, 5, 1, 4, 0x6B4630)
        stack.box(2, 11, 16, 1, 1, 2, 0x6B4630)
        stack.box(-19, -12, 24, 38, 24, 2, wood, material: .wood)
        stack.box(-19, 11, 24, 38, 1, 2, woodEdge, material: .wood)
        stack.box(8, -6, 26, 5, 5, 6, 0xB9BEC2, material: .metal)
        stack.box(9, -5, 32, 3, 3, 1, brass, material: .metal)
        for cx in [-10, -6, -2] { stack.box(cx, 4, 26, 2, 2, 2, 0xF3EEE4, material: .stone) }
        stack.box(18, -8, 20, 4, 2, 2, iron, material: .metal)
        stack.box(18, 6, 20, 4, 2, 2, iron, material: .metal)
        stack.box(21, -8, 20, 1, 16, 2, endGrain, material: .wood)
        let awningZ = 40
        for (px, py) in [(-17, -11), (15, -11), (-17, 9), (15, 9)] { stack.box(px, py, 26, 2, 2, awningZ - 26, iron, material: .metal) }
        for (stripe, x) in stride(from: -half, to: half, by: 4).enumerated() {
            let width = min(4, half - x), red = stripe.isMultiple(of: 2)
            let color: UInt32 = red ? 0xD9534A : 0xF6EBDD
            stack.box(x, -15, awningZ, width, 30, 3, color)
            stack.box(x, 14, awningZ - (red ? 3 : 2), width, 1, 3, color)
        }
        stack.box(-half, -15, awningZ + 3, 2 * half, 30, 1, 0xC2463E)
        stack.box(0, 12, awningZ - 3, 1, 1, 3, iron, material: .metal)
        stack.box(-1, 11, awningZ - 7, 3, 3, 4, 0xFFC779, material: .glass, emission: lantern)
        let balloons: [(Int, Int, UInt32)] = [(-16, -18, 0xE85D5D), (-11, -side + 2, 0xF2C14E), (-20, -14, 0x5EA4D8),
                                              (-9, -14, 0x7CC07A), (-15, -side + 3, 0xC77DD0)]
        let knot = (x: -16, y: -10, z: awningZ + 4)
        for (index, (bx, by, colour)) in balloons.enumerated() {
            let bob = Int((sin(Double(frame & 3) * .pi / 2 + Double(index) * 1.3) * 1.2).rounded())
            let rest = h - (index % 2) * 3 - (index == 4 ? 2 : 0)
            let top = index == 0 ? h : max(knot.z + 6, min(h, rest + min(0, bob) + (index.isMultiple(of: 2) ? -bounce : bounce)))
            let rise = top - 4 - knot.z
            for step in 0..<rise {
                let t = Double(step) / Double(max(1, rise))
                let sx = knot.x + Int((Double(bx - knot.x) * t).rounded())
                let sy = knot.y + Int((Double(by - knot.y) * t).rounded())
                stack.box(sx, sy, knot.z + step, 1, 1, 1, 0xE9E3D8)
            }
            stack.box(bx - 1, by - 1, top - 4, 3, 3, 4, colour)
            stack.box(bx - 2, by - 1, top - 3, 5, 3, 2, colour)
            stack.box(bx - 1, by - 2, top - 3, 3, 5, 2, colour)
        }
        return stack
    }

    static var cartLanternHeight: CGFloat { CityScale.world(35) }
}

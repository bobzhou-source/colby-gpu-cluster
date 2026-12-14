import SwiftUI

extension CityRenderer {
    func drawVoxelTree(context: inout GraphicsContext, tree: Tree, lollipop: Bool = false, surfaceZ: CGFloat = 0, wind: TreeWind? = nil) {
        let model = CityVoxelTree.model(for: tree, lollipop: lollipop)
        let anchor = IsoProjection.project(tree.x, tree.y, surfaceZ)
        let scale = model.scale(tree)
        if let wind, !reduceMotion, let field = voxelFrame {
            let shear = model.windShear(gust: wind.gust)
            // Skip distant shears smaller than half a Retina pixel at the
            // treetop. The full crown still draws.
            let projectedHeight = model.height(tree) * IsoProjection.fz * field.cameraScale
            let alwaysSway = field.rasterStride != 6
            if alwaysSway || projectedHeight * shear >= 0.25 {
                let time = wind.date.timeIntervalSinceReferenceDate
                let phase = Double(tree.x * 0.17 + tree.y * 0.11)
                let wave = 0.56 + 0.32 * sin(time * 1.24 + phase) + 0.12 * sin(time * 2.74 + phase)
                let bend = shear * CGFloat(wave)
                if alwaysSway || projectedHeight * bend >= 0.25 {
                    var crown = context
                    crown.concatenate(CGAffineTransform(a: 1, b: 0, c: -bend, d: 1, tx: bend * anchor.y, ty: 0))
                    drawVoxel(context: &crown, key: model.rawValue, at: anchor, surfaceZ: surfaceZ,
                              scale: scale, build: model.build)
                    return
                }
            }
        }
        drawVoxel(context: &context, key: model.rawValue, at: anchor, surfaceZ: surfaceZ, scale: scale, build: model.build)
    }

    func drawVoxelTreeShadow(context: inout GraphicsContext, tree: Tree, lollipop: Bool, z: CGFloat,
                             layer: CityVoxelStack.ShadowLayer = .combined) {
        let model = CityVoxelTree.model(for: tree, lollipop: lollipop)
        drawVoxelShadow(context: &context, key: model.rawValue, at: IsoProjection.project(tree.x, tree.y, z),
                        scale: model.scale(tree), layer: layer, build: model.build)
    }
}

/// The model key describes geometry only. Size is a stamp transform so a whole
/// grove shares the same six sets of normal maps and projected shadows.
enum CityVoxelTree: String {
    case pine = "tree.voxel.pine"
    case poplar = "tree.voxel.poplar"
    case birch = "tree.voxel.birch"
    case oak = "tree.voxel.oak"
    case cherry = "tree.voxel.cherry"
    case giant = "tree.voxel.giant"

    static func model(for tree: Tree, lollipop: Bool = false) -> Self {
        if tree.isGiant { return .giant }
        let species = tree.speciesKey(lollipop: lollipop)
        if tree.isBlooming(speciesKey: species) { return .cherry }
        switch species {
        case 0...4: return .pine
        case 5...7: return .poplar
        case 8...10: return .birch
        default: return .oak
        }
    }

    /// The native crown's highest voxel face, before applying the stamp scale.
    private var heightTexels: Int {
        switch self {
        case .pine: 178
        case .poplar: 183
        case .birch: 170
        case .cherry: 150
        case .oak: 156
        case .giant: CityScale.giantTreeHeightTexels
        }
    }

    private var trunkRadiusTexels: Int {
        switch self {
        case .giant: CityScale.giantTreeTrunkRadiusTexels
        case .oak: 9
        case .pine, .cherry: 7
        case .poplar, .birch: 4
        }
    }

    func windShear(gust: Double) -> CGFloat {
        CGFloat(0.025 + 0.14 * gust) * (self == .giant ? 0.30 : 1)
    }

    func scale(_ tree: Tree) -> CGFloat {
        self == .giant ? CityScale.giantTreeScale : CGFloat(tree.standardHeightTexels) / CGFloat(heightTexels)
    }

    func height(_ tree: Tree) -> CGFloat {
        self == .giant ? CityScale.giantTreeHeight : CityScale.world(tree.standardHeightTexels)
    }

    func trunkRadius(_ tree: Tree) -> CGFloat {
        self == .giant ? CityScale.giantTreeTrunkRadius : CityScale.world(trunkRadiusTexels) * scale(tree)
    }

    func canopyRadius(_ tree: Tree) -> CGFloat {
        // Rounded-up ground-plane radii of the foliage, not of the bole.
        let radius: Int
        switch self {
        case .pine: radius = 48
        case .poplar: radius = 22
        case .birch: radius = 42
        case .cherry: radius = 60
        case .oak, .giant: radius = 70
        }
        return CityScale.world(radius) * scale(tree)
    }

    func visualBounds(_ tree: Tree, baseZ: CGFloat = 0, includeWind: Bool = false) -> CGRect {
        // These are projected native texels: the crown's silhouette reaches
        // above its highest z face when the far branches project upscreen.
        let (side, top, bottom): (CGFloat, CGFloat, CGFloat)
        switch self {
        case .pine: (side, top, bottom) = (62, 186, 12)
        case .poplar: (side, top, bottom) = (28, 187, 7)
        case .birch: (side, top, bottom) = (57, 179, 7)
        case .cherry: (side, top, bottom) = (80, 164, 12)
        case .oak: (side, top, bottom) = (96, 182, 15)
        case .giant: (side, top, bottom) = (96, 182 + CGFloat(giantCrownLift), 22)
        }
        let foot = IsoProjection.project(tree.x, tree.y, baseZ)
        let pitch = scale(tree) * IsoProjection.s / CityScale.groundTexelsPerWorldUnit
        // The paint shear pivots at the foot. Bound its largest excursion
        // separately from the settled silhouette used for picking.
        let halfWidth = (side + (includeWind ? top * windShear(gust: 1) : 0)) * pitch
        return CGRect(x: foot.x - halfWidth, y: foot.y - top * pitch,
                      width: 2 * halfWidth, height: (top + bottom) * pitch)
    }

    private var giantCrownLift: Int { CityScale.giantTreeHeightTexels - Self.oak.heightTexels }

    func build() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let radius = trunkRadiusTexels
        // Splayed buttress roots emerge from a twisting, fluted bole.
        for i in 0..<6 {
            let a = Double(i) * .pi / 3 + 0.32
            let reach = Double(radius * 2 + i % 4)
            limb(&stack, from: (0, 0, radius + 4), to: (Int(cos(a) * reach), Int(sin(a) * reach), 1),
                 radius: radius / 2 + 1)
        }
        let stem = self == .pine ? 148 : self == .poplar ? 149 : 123
        limb(&stack, from: (0, 0, 0), to: (2, -2, stem), radius: radius)
        if self == .pine {
            pine(&stack)
        } else {
            crown(&stack)
        }
        return stack
    }

    private typealias Point = (x: Int, y: Int, z: Int)

    private func limb(_ stack: inout CityVoxelStack, from p: Point, to q: Point, radius: Int) {
        let dx = q.x - p.x, dy = q.y - p.y, dz = q.z - p.z
        let lateralSteps = (max(abs(dx), abs(dy)) + 1) / 2
        let steps = max(1, lateralSteps, (abs(dz) + 2) / 3)
        let bark: UInt32 = self == .birch ? 0xE5D9BF : self == .cherry ? 0x64404A : 0x79513D
        let ridge: UInt32 = self == .birch ? 0xFFF0D2 : self == .cherry ? 0x935C54 : 0xAB7950
        let seam: UInt32 = self == .birch ? 0x54484A : 0x503A39
        for i in 0...steps {
            let r = max(1, radius - (radius - 1) * i / steps)
            let x = p.x + dx * i / steps + (r > 2 ? (i / 4) % 2 : 0)
            let y = p.y + dy * i / steps
            let z = p.z + dz * i / steps
            let cut = r / 3
            let h = min(8, 3 + r)
            let base = max(0, z - (dz < 0 ? 1 : 0))
            stack.box(x - r, y - r + cut, base, 2 * r, 2 * (r - cut), h, bark, material: .wood)
            stack.box(x - r + cut, y - r, base, 2 * (r - cut), 2 * r, h, bark, material: .wood)
            if r > 2 {
                stack.box(x - 1, y + r - 1, base, 2, 1, h, ridge, material: .wood)
                let knot = self == .birch && i % 3 == 0
                stack.box(x + r - 1, y - r / 2, base, 1, knot ? r : 1, knot ? 2 : h, seam, material: .wood)
            }
        }
    }

    /// Four whorls. Each spray droops outwards, with a dark skirt and a
    /// raised spine that catches light independently of its neighbours.
    private func pine(_ stack: inout CityVoxelStack) {
        let needles: [UInt32] = [0x294849, 0x365A4D, 0x476B50, 0x597E52, 0x759451, 0x96A95A]
        for (tier, reach) in [44, 37, 29, 20].enumerated() {
            let count = 11 - tier
            let base = 71 + tier * 22
            for i in 0..<count {
                let a = Double(i) * 2 * .pi / Double(count) + Double(tier) * 0.83
                let u = cos(a), v = sin(a)
                let length = reach - (i * 7 + tier) % 6
                for offset in stride(from: 0, through: length, by: 4) {
                    let t = Double(offset) / Double(length)
                    let r = 3 + Int((1 - t) * 5 + sin(t * .pi) * 4)
                    let x = Int(u * Double(offset)), y = Int(v * Double(offset))
                    let z = base + Int((1 - t) * 31) - (i * 3 % 5)
                    let tone = 2 + (i + tier) % 2 + (tier > 1 ? 1 : 0)
                    let normal = SIMD3<Float>(Float(u), Float(v), 1.1)
                    stack.box(x - r, y - r, z - 6, 2 * r, 2 * r, 9, needles[tier / 2], material: .foliage, ao: 24)
                    stack.box(x - r, y - r, z, 2 * r, 2 * r, 8, needles[tone], material: .foliage, normal: normal)
                    stack.box(x - r / 2, y - r / 2, z + 7, r, r, 3, needles[tone + 1], material: .foliage, normal: normal)
                }
            }
        }
    }

    private var leaves: [UInt32] {
        switch self {
        case .cherry: [0x79455F, 0xA85E78, 0xCB7888, 0xE5949A, 0xF6B2AD, 0xFFD6BC, 0xFFF0D2]
        case .birch: [0x36574A, 0x476B50, 0x5C8053, 0x749451, 0x8FAB62, 0xA7B96D, 0xC2CC80]
        case .poplar: [0x324D45, 0x426748, 0x537B4C, 0x72944C, 0x8AA451, 0xA3B65B, 0xB9C972]
        default: [0x304C45, 0x3C6049, 0x4C714C, 0x5E844C, 0x78974F, 0x93AB58, 0xB6C36D]
        }
    }

    private func crown(_ stack: inout CityVoxelStack) {
        // (whorl count, centre height, branch reach, lobe radius, vertical radius)
        let whorls: [(Int, Int, Int, Int, Int)]
        switch self {
        case .birch: whorls = [(5, 77, 24, 16, 22), (4, 110, 19, 17, 23), (1, 144, 0, 21, 25)]
        case .poplar: whorls = [(5, 68, 10, 10, 32), (4, 105, 9, 10, 35), (1, 144, 0, 13, 38)]
        case .cherry: whorls = [(7, 88, 35, 21, 21), (4, 113, 21, 24, 20), (1, 131, 0, 26, 20)]
        default: whorls = [(8, 88, 43, 23, 21), (5, 113, 28, 27, 24), (1, 132, 0, 31, 24)]
        }
        let palette = leaves
        let crownLift = self == .giant ? giantCrownLift : 0
        for (tier, whorl) in whorls.enumerated() {
            let (count, base, reach, radius, height) = whorl
            let z = base + crownLift
            for i in 0..<count {
                let a = Double(i) * 2 * .pi / Double(count) + Double(tier) * 0.55
                let x = Int(cos(a) * Double(reach)), y = Int(sin(a) * Double(reach))
                // Let the sunward sprays lift at their tips, opening a window
                // onto the branching trunk below the spreading lower skirt.
                let lift = tier == 0 ? max(0, (x + y) / 3) : 0
                let center = (x, y, z + lift + (i * 7) % 11 - 4)
                if reach > 0 {
                    let fork = (x / 2, y / 2, z - 23)
                    let r = self == .giant ? 7 : self == .oak ? 5 : 3
                    limb(&stack, from: (1, -1, z - 41), to: fork, radius: r)
                    limb(&stack, from: fork, to: center, radius: r - 1)
                }
                lobe(&stack, center: center, radius: radius, height: height, palette: palette, seed: tier * 23 + i)
            }
        }
    }

    /// Sample an ellipsoid by vertical columns. Split each at the equator
    /// so the cool underside is visible even under flat noon illumination.
    private func lobe(_ stack: inout CityVoxelStack, center: Point, radius: Int, height: Int, palette: [UInt32], seed: Int) {
        let step = radius < 18 ? 3 : 4
        for dy in stride(from: -radius, through: radius, by: step) {
            for dx in stride(from: -radius, through: radius, by: step) {
                let hash = (dx + 67) * 151 + (dy + 71) * 349 + seed * 281
                let noise = (hash * hash / 73) % 101
                let u = Float(dx) / Float(radius), v = Float(dy) / Float(radius)
                let depth = 1 - u * u - v * v + Float(noise - 50) * 0.002
                guard depth > 0 else { continue }
                let t = depth.squareRoot()
                let h = max(2, Int(t * Float(height)))
                let x = center.x + dx - step / 2, y = center.y + dy - step / 2
                let z = center.z + noise % 5 - 2
                let tone = min(5, 2 + Int(t * 2.5) + (noise > 65 ? 1 : 0))
                let normal = SIMD3<Float>(u, v, t * Float(radius) / Float(height))
                stack.box(x, y, z - h, step, step, h, palette[noise % 2], material: .foliage,
                          normal: SIMD3<Float>(u, v, -0.35), ao: 20)
                stack.box(x, y, z, step, step, h, palette[tone], material: .foliage, normal: normal)
                if noise > 77 || (self == .cherry && t > 0.76 && noise > 48) {
                    let tip = self == .cherry ? 6 : min(6, tone + 1)
                    stack.box(x - 1, y, z + h - 1, step + 1, 2, 3, palette[tip], material: .foliage, normal: normal)
                    stack.box(x + 1, y - 1, z + h, 2, step + 1, 2, palette[tip], material: .foliage, normal: normal)
                }
            }
        }
    }
}

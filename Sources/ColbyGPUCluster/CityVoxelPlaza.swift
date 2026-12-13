import CoreGraphics
import Foundation

/// Plaza centrepieces: the carved tiered fountain and the striped vendor cart.
extension CityVoxelProps {
    /// Number of clocked jet-sparkle frames in the fountain model.
    static let fountainFrames = 4

    /// Fills one octagonal layer (apothem `outer`) minus an optional
    /// octagonal hole (apothem `inner`), in two-texel rows.
    private static func octagon(_ stack: inout CityVoxelStack, outer: Int, inner: Int = 0, z: Int, h: Int,
                                color: (Int) -> UInt32, material: CityVoxelMaterial = .stone, emission: UInt8 = 0) {
        func reach(_ apothem: Int, _ y: Int) -> Int {
            let diagonal = Int((CGFloat(apothem) * CGFloat(2).squareRoot()).rounded(.down))
            return max(0, min(apothem, diagonal - abs(y)))
        }
        var y = -outer
        while y < outer {
            let rowH = min(2, outer - y)
            let centre = y >= 0 ? y + rowH : y
            let far = reach(outer, centre)
            let hole = inner > 0 && abs(centre) < inner ? reach(inner, centre) : 0
            if far > 0 {
                if hole > 0 {
                    stack.box(-far, y, z, far - hole, rowH, h, color(y), material: material, emission: emission)
                    stack.box(hole, y, z, far - hole, rowH, h, color(y + 1), material: material, emission: emission)
                } else {
                    stack.box(-far, y, z, 2 * far, rowH, h, color(y), material: material, emission: emission)
                }
            }
            y += rowH
        }
    }

    /// Octagonal carved-stone fountain: stepped plinth, panelled rim around a
    /// translucent basin, a pedestal bowl and a brass finial with clocked jet
    /// sparkles. `glow` lights the four rim lamps and the basin at night.
    static func fountain(frame: Int, glow: UInt8 = 0, pressure: Int = 2, waterOn: Bool = true) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.fountain
        let a = size.lengthTexels / 2, h = size.heightTexels
        let stone: UInt32 = 0xBFB29C, stoneLit: UInt32 = 0xD8CCB5, stoneDeep: UInt32 = 0x9C907E
        // Plinth step, panelled rim wall, coping.
        octagon(&stack, outer: a, z: 0, h: 2, color: { _ in stoneDeep })
        octagon(&stack, outer: a - 2, inner: a - 8, z: 2, h: 5, color: { y in (y / 6) & 1 == 0 ? stone : 0xB0A38D })
        octagon(&stack, outer: a - 1, inner: a - 8, z: 7, h: 1, color: { _ in stoneLit })
        // Basin water: translucent glass, lifted by the night glow.
        octagon(&stack, outer: a - 8, z: 2, h: 4, color: { y in (y / 4) & 1 == 0 ? 0x5FA9CC : 0x6DB7D6 },
                material: .glass, emission: glow / 3)
        // Pedestal, upper bowl with its own pool, finial and the jet.
        octagon(&stack, outer: 7, z: 6, h: 10, color: { y in y < 0 ? stoneDeep : stone })
        octagon(&stack, outer: 17, inner: 13, z: 16, h: 3, color: { _ in stone })
        octagon(&stack, outer: 17, inner: 13, z: 19, h: 1, color: { _ in stoneLit })
        octagon(&stack, outer: 13, z: 16, h: 2, color: { _ in 0x6DB7D6 }, material: .glass, emission: glow / 3)
        octagon(&stack, outer: 4, z: 18, h: 4, color: { _ in stone })
        octagon(&stack, outer: 2, z: 22, h: 3, color: { _ in brass }, material: .metal)
        // Rim lamps on the four diagonal panels.
        let lamp = Int(CGFloat(a - 4) * 0.70)
        for (sx, sy) in [(-1, -1), (1, -1), (-1, 1), (1, 1)] {
            stack.box(sx * lamp - 1, sy * lamp - 1, 8, 2, 2, 2, brass, material: .metal)
            stack.box(sx * lamp - 1, sy * lamp - 1, 10, 2, 2, 2, 0xFFD38A, material: .glass, emission: glow)
        }
        guard waterOn else { return stack }
        let jetHeight = h - (2 - pressure) * (h - 26) / 3
        stack.box(-1, -1, 25, pressure > 0 ? 2 : 1, pressure > 0 ? 2 : 1,
                  jetHeight - 25, 0xD6EEF8, material: .glass, emission: 24)
        // Sparkle drops arc from the finial and the bowl lip; four frames
        // advance them around the fountain.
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

    /// Fountain basin light, in world units above the plaza floor.
    static let fountainLightHeight: CGFloat = 0.45
    static let fountainLightColor: UInt32 = 0xFFC27A

    /// Striped-awning coffee cart on spoked wheels with a lantern under the
    /// awning and a balloon bunch tethered to the back post.
    static func vendorCart(frame: Int, lantern: UInt8 = 0, bounce: Int = 0) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.cart
        let half = size.lengthTexels / 2, side = size.widthTexels / 2, h = size.heightTexels
        let paint: UInt32 = 0x4F8C88, paintLit: UInt32 = 0x68A6A0, trim: UInt32 = 0xEADBC2
        // Two spoked wheels on the long sides.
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
        // Body, panel, counter.
        stack.box(-18, -11, 8, 36, 22, 16, paint, material: .wood)
        stack.box(-18, 10, 8, 36, 1, 16, paintLit, material: .wood)
        stack.box(-18, -11, 8, 36, 22, 2, 0x3E6C69, material: .wood)
        stack.box(-11, 11, 13, 22, 1, 8, trim, material: .wood)
        stack.box(-3, 11, 15, 5, 1, 4, 0x6B4630, material: .matte)
        stack.box(2, 11, 16, 1, 1, 2, 0x6B4630, material: .matte)
        stack.box(-19, -12, 24, 38, 24, 2, wood, material: .wood)
        stack.box(-19, 11, 24, 38, 1, 2, woodEdge, material: .wood)
        // Counter goods: urn and cups.
        stack.box(8, -6, 26, 5, 5, 6, 0xB9BEC2, material: .metal)
        stack.box(9, -5, 32, 3, 3, 1, brass, material: .metal)
        for cx in [-10, -6, -2] {
            stack.box(cx, 4, 26, 2, 2, 2, 0xF3EEE4, material: .stone)
        }
        // Push handle and awning posts.
        stack.box(18, -8, 20, 4, 2, 2, iron, material: .metal)
        stack.box(18, 6, 20, 4, 2, 2, iron, material: .metal)
        stack.box(21, -8, 20, 1, 16, 2, endGrain, material: .wood)
        let awningZ = 40
        for (px, py) in [(-17, -11), (15, -11), (-17, 9), (15, 9)] {
            stack.box(px, py, 26, 2, 2, awningZ - 26, iron, material: .metal)
        }
        // Striped awning spanning the full cart ruler, scalloped front valance.
        var stripe = 0
        while -half + stripe * 4 < half {
            let x = -half + stripe * 4
            let width = min(4, half - x)
            let colour: UInt32 = stripe & 1 == 0 ? 0xD9534A : 0xF6EBDD
            stack.box(x, -15, awningZ, width, 30, 3, colour, material: .matte)
            stack.box(x, 14, awningZ - (stripe & 1 == 0 ? 3 : 2), width, 1, 3, colour, material: .matte)
            stripe += 1
        }
        stack.box(-half, -15, awningZ + 3, 2 * half, 30, 1, 0xC2463E, material: .matte)
        // Lantern hanging under the awning front.
        stack.box(0, 12, awningZ - 3, 1, 1, 3, iron, material: .metal)
        stack.box(-1, 11, awningZ - 7, 3, 3, 4, 0xFFC779, material: .glass, emission: lantern)
        // Balloon bunch tethered above the back post, bobbing by frame. The
        // first balloon tops the ruler; the bunch drifts to its far edge.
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
                stack.box(sx, sy, knot.z + step, 1, 1, 1, 0xE9E3D8, material: .matte)
            }
            stack.box(bx - 1, by - 1, top - 4, 3, 3, 4, colour, material: .matte)
            stack.box(bx - 2, by - 1, top - 3, 5, 3, 2, colour, material: .matte)
            stack.box(bx - 1, by - 2, top - 3, 3, 5, 2, colour, material: .matte)
        }
        return stack
    }

    /// Hanging cart lantern, in world units above the cart's ground.
    static var cartLanternHeight: CGFloat { CityScale.world(35) }
}

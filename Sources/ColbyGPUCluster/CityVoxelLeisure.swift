import CoreGraphics
import Foundation

/// Lawn leisure and café furniture, in ground texels. Every model is
/// centred on its stamp origin so its extremes match its `CityScale` ruler.
extension CityVoxelProps {
    // MARK: Picnic

    /// Red gingham cloth with two set plates. The cloth is one texel thick;
    /// the plates and their snacks are flush inlays on top of it.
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
                stack.box(x0 + i * check, y0 + j * check, 0, check, check, 1, tone, material: .matte)
            }
        }
        // Hem along the two camera-facing edges.
        stack.box(x0, y0 + d - 1, 0, w, 1, 1, 0xA9393D, material: .matte)
        stack.box(x0 + w - 1, y0, 0, 1, d, 1, 0xA9393D, material: .matte)
        // Plates in front of each sitter, a snack on each.
        for (px, py, snack) in [(-12, 6, UInt32(0xD7A04A)), (8, -10, UInt32(0x7FAF5A))] {
            stack.box(px - 3, py - 3, 1, 6, 6, 1, 0xF7F2E6, material: .stone)
            stack.box(px - 3, py + 2, 1, 6, 1, 1, 0xD9D2C2, material: .stone)
            stack.box(px - 1, py - 1, 1, 2, 2, 1, snack, material: .matte)
        }
        return stack
    }

    /// Lidded wicker basket with a bent-cane handle, waist-high to a sitter.
    static func picnicBasket() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.picnicBasket
        let w = size.lengthTexels, d = size.widthTexels, h = size.heightTexels
        let x0 = -w / 2, y0 = -d / 2
        let body = h - 3
        for z in 0..<body {
            stack.box(x0, y0, z, w, d, 1, z & 1 == 0 ? 0xB98A4E : 0x9A6B3A, material: .wood)
        }
        stack.box(x0, y0, body, w, d, 1, 0xC79A5C, material: .wood)
        stack.box(x0 + 2, y0 + 1, body, 4, d - 2, 1, 0xC4474A, material: .matte)
        stack.box(x0 + 1, -1, body + 1, 1, 2, 2, 0x7C5530, material: .wood)
        stack.box(x0 + w - 2, -1, body + 1, 1, 2, 2, 0x7C5530, material: .wood)
        stack.box(x0 + 1, -1, h - 1, w - 2, 2, 1, 0x8E6338, material: .wood)
        return stack
    }

    // MARK: Kite

    /// Height of the kite's tail below the diamond, in ground texels.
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
            stack.box(-reach, -1, z, reach, 2, 1, upper ? 0xD84A3F : 0xF2C14E, material: .matte)
            stack.box(1, -1, z, reach - 1, 2, 1, upper ? 0xF2C14E : 0xD84A3F, material: .matte)
            stack.box(0, -1, z, 1, 2, 1, 0x5B3A28, material: .wood)
        }
        let phase = Double(frame & 3) * .pi / 2
        for row in 0..<base {
            let sway = Int((2.2 * sin(Double(base - row) * 0.42 + phase) * Double(base - row) / Double(base)).rounded())
            stack.box(sway, 0, row, 1, 1, 1, 0x3E3A45, material: .matte)
            if row == 3 || row == 8 || row == 13 {
                let bow: UInt32 = row == 8 ? 0x5E9FD6 : 0xE0605A
                stack.box(sway - 2, 0, row, 2, 1, 1, bow, material: .matte)
                stack.box(sway + 1, 0, row, 2, 1, 1, bow, material: .matte)
            }
        }
        return stack
    }

    // MARK: Ball

    /// A two-tone play ball, five-ish texels across, pivot at its bottom.
    static func playBall() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let r = CityScale.Prop.playBall.lengthTexels / 2
        stack.box(-r + 1, -r + 1, 0, 2 * r - 2, 2 * r - 2, 1, 0xC23B37, material: .matte)
        stack.box(-r, -r + 1, 1, 2 * r, 2 * r - 2, 2 * r - 2, 0xE2544A, material: .matte)
        stack.box(-r + 1, -r, 1, 2 * r - 2, 2 * r, 2 * r - 2, 0xE2544A, material: .matte)
        stack.box(-r + 1, -r, 2, 2 * r - 2, 2 * r, 1, 0xF6F0E2, material: .matte)
        stack.box(-r, -r + 1, 2, 2 * r, 2 * r - 2, 1, 0xF6F0E2, material: .matte)
        stack.box(-r + 1, -r + 1, 2 * r - 1, 2 * r - 2, 2 * r - 2, 1, 0xF6E06A, material: .matte)
        return stack
    }

    // MARK: Gardening

    /// Raised timber bed of dark soil, lettuces, a tomato cane and marigolds.
    static func gardenBed() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.gardenBed
        let w = size.lengthTexels, d = size.widthTexels, h = size.heightTexels
        let x0 = -w / 2, y0 = -d / 2
        let board: UInt32 = 0x8A5A38, boardLit: UInt32 = 0xA9744A
        let wall = h - 3
        stack.box(x0 + 2, y0 + 2, 0, w - 4, d - 4, wall - 1, 0x4A3326, material: .matte)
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
        // Tomato cane with fruit, and a marigold pair at the near corner.
        stack.box(9, -4, soil, 2, 2, h - soil - 1, 0x4F7A34, material: .foliage)
        stack.box(8, -5, soil + 2, 4, 3, 1, 0x63913F, material: .foliage)
        stack.box(11, -3, soil + 1, 1, 1, 1, 0xD9402F, material: .matte)
        stack.box(8, -4, h - 1, 2, 1, 1, 0xE0472F, material: .matte)
        for mx in [3, 8] {
            stack.box(mx, 3, soil, 2, 2, 1, 0x5A8A3A, material: .foliage)
            stack.box(mx, 3, soil + 1, 2, 2, 1, 0xF2A13A, material: .matte)
        }
        return stack
    }

    /// Galvanised watering can: body, rolled rim, loop handle and rose spout.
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

    /// Round wooden bistro top on an iron pedestal with two coffee cups.
    static func bistroTable(candle: UInt8 = 0) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let size = CityScale.Prop.bistroTable
        let r = size.lengthTexels / 2, h = size.heightTexels
        let top = h - 2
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
            stack.box(cx, cy, top, 2, 2, 2, 0xF3EEE4, material: .stone)
            stack.box(cx, cy, top + 1, 2, 2, 1, 0x6B4630, material: .matte)
        }
        if candle > 0 {
            stack.box(0, 2, top, 1, 1, 2, 0xFFD27A, material: .glass, emission: candle)
        }
        return stack
    }

    /// Bistro chair seat and legs in the sitter's frame (facing +X). The
    /// seat top sits at the seated pose's thigh height.
    static func bistroChairSeat() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let half = CityScale.Prop.bistroChair.widthTexels / 2
        for (lx, ly) in [(-3, -half), (1, -half), (-3, half - 1), (1, half - 1)] {
            stack.box(lx, ly, 0, 1, 1, bistroSeatTopTexels - 1, iron, material: .metal)
        }
        stack.box(-3, -half, bistroSeatTopTexels - 1, 5, 2 * half, 1, 0xB65B4B, material: .wood)
        return stack
    }

    /// Bistro chair backrest behind the sitter (−X side of the seat).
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

    static let bistroSeatTopTexels = 3
}

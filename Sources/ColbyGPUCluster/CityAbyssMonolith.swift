import CoreGraphics

/// The full horizontal envelope of a basalt spire, including overhangs,
/// is the same footprint used for clearance and for world depth ordering.
struct CityAbyssMonolith: Sendable, Equatable {
    let variant: Int
    let center: CGPoint

    var footprint: CGRect {
        CityAbyssBasalt.shapes[variant].footprint.offsetBy(dx: center.x, dy: center.y)
    }

    var height: CGFloat { CityAbyssBasalt.shapes[variant].height }
    var stackKey: String { CityAbyssBasalt.shapes[variant].key }
}

enum CityAbyssBasalt {
    static let scale: CGFloat = 4
    private static let pitch = scale / CityScale.groundTexelsPerWorldUnit

    struct Shape: Sendable {
        fileprivate struct Stratum: Sendable {
            let x, y, z, depth, height: Int
            let color: UInt32
            let ao: UInt8
        }

        let key: String
        let footprint: CGRect
        let height: CGFloat
        fileprivate let strata: [Stratum]

        func stack() -> CityVoxelStack {
            var stack = CityVoxelStack()
            for seam in strata {
                stack.box(seam.x, seam.y, seam.z, 1, seam.depth, seam.height, seam.color,
                          material: .slate, ao: seam.ao)
            }
            return stack
        }
    }

    static let shapes: [Shape] = [
        make(0, height: 42, radiusX: 8, radiusY: 7, leanX: 9, leanY: -4),
        make(1, height: 30, radiusX: 9, radiusY: 6, leanX: -4, leanY: 6),
        make(2, height: 52, radiusX: 8, radiusY: 7, leanX: -9, leanY: 4),
        make(3, height: 36, radiusX: 7, radiusY: 8, leanX: 5, leanY: 7),
    ]

    private static func make(_ variant: Int, height: Int, radiusX: Int, radiusY: Int,
                             leanX: Int, leanY: Int) -> Shape {
        let shelves: [CGFloat] = [1, 0.89, 0.93, 0.72, 0.77, 0.58, 0.46]
        let colors: [UInt32] = [0x39464A, 0x465254, 0x586365, 0x4B565A, 0x343F45]
        var strata: [Shape.Stratum] = []
        strata.reserveCapacity(96)
        var minX = 0, minY = 0, maxX = 0, maxY = 0, maxZ = 0
        for (level, extent) in shelves.enumerated() {
            let t = CGFloat(level) / CGFloat(shelves.count - 1)
            let cx = Int((CGFloat(leanX) * t).rounded()), cy = Int((CGFloat(leanY) * t).rounded())
            let rx = Int((CGFloat(radiusX) * extent).rounded())
            let ry = Int((CGFloat(radiusY) * extent).rounded())
            let z = level * height / shelves.count
            let thickness = (level + 1) * height / shelves.count - z
            for column in -rx..<rx {
                let x = cx + column
                let chamfer = max(0, abs(column) - rx / 2)
                let seam = (column + 18 + 2 * variant) % 5
                let chip = (column + 23 + level * 3 + variant) % 4 == 0 ? 1 : 0
                let lip = max(1, ry - chamfer - chip)
                let y = cy - lip + (seam == 1 && level > 0 ? 1 : 0)
                let depth = cy + lip - y - (seam == 3 ? 1 : 0)
                guard depth > 0 else { continue }
                let cap = level == shelves.count - 1
                let rise = cap ? max(1, thickness - (leanX > 0 ? rx - column - 1 : rx + column) - chip) : thickness
                let color: UInt32 = level == 0 ? (seam == 1 ? 0x263236 : 0x303C3F)
                    : (cap && seam != 0 ? 0x677273 : colors[seam])
                strata.append(.init(x: x, y: y, z: z, depth: depth, height: rise, color: color,
                                    ao: seam == 0 || level == 0 ? 76 : 26))
                minX = min(minX, x); maxX = max(maxX, x + 1)
                minY = min(minY, y); maxY = max(maxY, y + depth)
                maxZ = max(maxZ, z + rise)
            }
        }
        return Shape(key: "fantasy.rlyeh.basalt.\(variant)",
                     footprint: CGRect(x: CGFloat(minX) * pitch, y: CGFloat(minY) * pitch,
                                       width: CGFloat(maxX - minX) * pitch, height: CGFloat(maxY - minY) * pitch),
                     height: CGFloat(maxZ) * pitch, strata: strata)
    }
}

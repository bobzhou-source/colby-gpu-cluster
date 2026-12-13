import CoreGraphics
import Foundation

/// Twin-arch stone bridge built to `CityBridge.deck`, in model texels at
/// `CityBridge.modelScale` (18 per world unit). The span (cobbled deck and
/// the camera-facing spandrel face with its arches) is one ground-level
/// stamp centred on the deck; the two parapets are separate stamps so they
/// depth-sort against the traffic and the ferry.
extension CityVoxelProps {
    struct BridgeLayout: Sendable {
        let halfLength: Int
        let halfWidth: Int
        let parapet: Int
        let drop: Int
        let pierCentre: Int
        let pierHalf: Int
        let arches: [(centre: Double, half: Double)]

        static let current = BridgeLayout()

        private init() {
            let t = CityBridge.modelTexelsPerWorldUnit
            let deck = CityBridge.deck
            halfLength = Int((deck.height * t / 2).rounded())
            halfWidth = Int((deck.width * t / 2).rounded())
            parapet = Int((CityBridge.parapetDepth * t).rounded())
            drop = Int((CityBridge.waterDrop * t).rounded())
            let layout = CityBridge.arches
            func local(_ y: CGFloat) -> Double { Double((y - deck.midY) * t) }
            pierCentre = Int(((local(layout.pier.lowerBound) + local(layout.pier.upperBound)) / 2).rounded())
            pierHalf = Int(((local(layout.pier.upperBound) - local(layout.pier.lowerBound)) / 2).rounded())
            arches = [layout.first, layout.second].map { span in
                let a = local(span.lowerBound), b = local(span.upperBound)
                return ((a + b) / 2, (b - a) / 2)
            }
        }

        /// Height of the arch soffit above the face bottom at local `y`, or
        /// nil outside both arches.
        func soffit(atColumn y: Int) -> Int? {
            let centre = Double(y) + 0.5
            for arch in arches where abs(centre - arch.centre) < arch.half {
                let u = (centre - arch.centre) / arch.half
                // Low segmental arches: the voussoir ring (3 texels) stays
                // under the deck's string course (2 texels).
                let rise = min(arch.half * 0.92, Double(drop - 6))
                return 1 + Int((rise * (1 - u * u).squareRoot()).rounded())
            }
            return nil
        }
    }

    private static let cobbles: [UInt32] = [0x8F8A84, 0x9C958C, 0x857F7A, 0xA39B90, 0x938C83]
    private static let ashlar: [UInt32] = [0xB2A691, 0xA79A86, 0xBDB19C, 0x9E927F]

    private static func hash(_ a: Int, _ b: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663)
        h ^= h >> 13
        h = h &* 0x5BD1E995
        return Int(h >> 7)
    }

    /// Cobbled deck plus the near spandrel face, two arches and the pier.
    static func bridgeSpan() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let b = BridgeLayout.current
        let hl = b.halfLength, hw = b.halfWidth, p = b.parapet
        // Mortar bed under the cobbles and the parapet footings.
        stack.box(-hw - p, -hl, 0, 2 * (hw + p), 2 * hl, 1, 0x6A645E, material: .stone)
        // Running-bond cobble courses across the carriageway; granite
        // thresholds where the asphalt approaches meet the deck.
        var row = 0
        var y = -hl
        while y < hl {
            let depth = min(3, hl - y)
            let threshold = y < -hl + 4 || y + depth > hl - 4
            if threshold {
                var x = -hw
                var slab = 0
                while x < hw {
                    let length = min(12, hw - x)
                    stack.box(x, y, 0, length - 1, depth, 1, slab & 1 == 0 ? 0xB3AA9C : 0xA9A092, material: .stone)
                    x += length
                    slab += 1
                }
            } else {
                var x = -hw - (row & 1) * 2
                var stone = 0
                while x < hw {
                    let start = max(-hw, x), end = min(hw, x + 4)
                    if end > start {
                        stack.box(start, y, 0, end - start, depth - 1, 1, cobbles[hash(row, stone) % cobbles.count],
                                  material: .stone)
                    }
                    x += 5
                    stone += 1
                }
            }
            y += depth
            row += 1
        }
        // Granite kerbs along both edges of the carriageway.
        stack.box(-hw, -hl, 0, 3, 2 * hl, 1, 0xA8A196, material: .stone)
        stack.box(hw - 3, -hl, 0, 3, 2 * hl, 1, 0xA8A196, material: .stone)

        // Near spandrel face: ashlar courses with the arch openings cut out.
        let face = hw + p
        let bottom = -b.drop
        let course = 3
        let courses = (b.drop + course - 1) / course
        for c in 0..<courses {
            let z0 = bottom + c * course
            let z1 = min(0, z0 + course)
            var runStart = -hl
            var runKey: (low: Int, color: UInt32)? = nil
            func flush(_ end: Int) {
                guard let key = runKey, end > runStart else { return }
                stack.box(face - 3, runStart, key.low, 3, end - runStart, z1 - key.low, key.color, material: .stone)
            }
            for yi in -hl...hl {
                var key: (low: Int, color: UInt32)? = nil
                if yi < hl {
                    let low = b.soffit(atColumn: yi).map { max(z0, bottom + $0) } ?? z0
                    if low < z1 {
                        let block = (yi + hl + (c & 1) * 4) / 8
                        let wet = c == 0
                        key = (low, wet ? 0x5C6656 : ashlar[hash(c, block) % ashlar.count])
                    }
                }
                if key?.low != runKey?.low || key?.color != runKey?.color {
                    flush(yi)
                    runStart = yi
                    runKey = key
                }
            }
        }
        // Voussoir rings and dark recesses under each arch.
        for yi in -hl..<hl {
            guard let soffit = b.soffit(atColumn: yi) else { continue }
            let ring: UInt32 = ((yi + hl) / 3) & 1 == 0 ? 0xCFC3AC : 0xB9AC95
            stack.box(face - 3, yi, bottom + soffit, 3, 1, 3, ring, material: .stone)
            stack.box(face - 12, yi, bottom, 2, 1, soffit, 0x283348, material: .matte)
            stack.box(face - 10, yi, bottom, 7, 1, 1, 0x34506A, material: .glass)
        }
        // Pier cutwater pointing downstream toward the camera.
        let cutwaterTop = bottom + 1 + min(b.drop - 6, b.pierHalf + 4)
        for k in 0..<5 {
            let half = b.pierHalf - k * b.pierHalf / 5
            guard half > 0 else { break }
            stack.box(face + k, b.pierCentre - half, bottom, 1, 2 * half, cutwaterTop - bottom - k,
                      k & 1 == 0 ? 0xA79A86 : 0xB2A691, material: .stone)
        }
        stack.box(face, b.pierCentre - b.pierHalf, bottom, 5, 2 * b.pierHalf, 2, 0x5C6656, material: .stone)
        // String course at deck level.
        stack.box(face, -hl, -2, 1, 2 * hl, 2, 0xD2C6AF, material: .stone)
        return stack
    }

    /// Carved stone parapet with coping, pilasters at the ends and over the
    /// pier, and a timber rail on short posts, waist-high to a walker (rail
    /// top 8 model texels, about 0.44 world units). Local X spans the
    /// parapet depth; the deck runs along local Y.
    static func bridgeParapet() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let b = BridgeLayout.current
        let hl = b.halfLength, p = b.parapet
        let x0 = -p / 2
        let top = parapetTopTexels
        for c in 0..<2 {
            var y = -hl + (c & 1) * 4
            var block = 0
            if c & 1 == 1 {
                stack.box(x0, -hl, c * 2, p, 4, 2, ashlar[hash(c + 7, -1) % ashlar.count], material: .stone)
            }
            while y < hl {
                let length = min(8, hl - y)
                stack.box(x0, y, c * 2, p, length, 2, ashlar[hash(c + 7, block) % ashlar.count], material: .stone)
                y += length
                block += 1
            }
        }
        stack.box(x0 - 1, -hl, 4, p + 2, 2 * hl, 1, 0xD2C6AF, material: .stone)
        var post = -hl + 9
        while post < hl - 9 {
            if abs(post - b.pierCentre) > 8 {
                stack.box(-1, post, 5, 2, 2, 2, endGrain, material: .wood)
            }
            post += 12
        }
        stack.box(-1, -hl, 7, 2, 2 * hl, 1, woodEdge, material: .wood)
        stack.box(-1, -hl, 7, 1, 2 * hl, 1, wood, material: .wood)
        for centre in [-hl + 6, b.pierCentre, hl - 6] {
            stack.box(x0 - 1, centre - 5, 0, p + 2, 10, top - 1, 0xBDB19C, material: .stone)
            stack.box(x0 - 2, centre - 6, top - 1, p + 4, 12, 1, 0xD8CCB5, material: .stone)
        }
        return stack
    }

    /// Pilaster cap height above the deck, where the lamps stand.
    static let parapetTopTexels = 10
}

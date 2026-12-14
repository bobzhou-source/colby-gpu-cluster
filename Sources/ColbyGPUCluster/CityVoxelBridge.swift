import CoreGraphics

/// Stone bridge built at 18 texels per world unit. The shared stamp pivot
/// and cast receiver are both the river surface; negative Z is submerged.
extension CityVoxelProps {
    struct BridgeLayout: Sendable {
        let halfLength: Int
        let halfWidth: Int
        let parapet: Int
        let ground: Int
        let foundation: Int
        let pierCentre: Int
        let pierHalf: Int
        let cutwater: Int
        private let columns: [Column]

        private struct Column: Equatable, Sendable {
            let deck: Int
            let soffit: Int?
            let bed: Int
        }

        static let current = BridgeLayout()

        private init() {
            let t = CityBridge.modelTexelsPerWorldUnit
            let deck = CityBridge.deck
            let bridge = CityBridge.shared
            func localY(_ y: CGFloat) -> Int { Int(((y - deck.midY) * t).rounded()) }
            func localZ(_ z: CGFloat) -> Int { Int(((z - CityWaterline.surfaceZ) * t).rounded()) }
            let hl = Int((deck.height * t / 2).rounded())
            let bedrock = localZ(CityBridge.foundationZ)
            let street = localZ(0)
            let north = localY(CityBridge.wetSpan.lowerBound), south = localY(CityBridge.wetSpan.upperBound)
            halfLength = hl
            halfWidth = Int((deck.width * t / 2).rounded())
            parapet = Int((CityBridge.parapetDepth * t).rounded())
            ground = street
            foundation = bedrock
            pierCentre = localY(CityBridge.crownY)
            pierHalf = Int(((CityBridge.arches.pier.upperBound - CityBridge.crownY) * t).rounded())
            cutwater = Int((CityBridge.cutwaterReach * t).rounded())
            let spandrel = Int((CityBridge.spandrelDepth * t).rounded(.up))
            columns = (-hl..<hl).map { y in
                let worldY = deck.midY + (CGFloat(y) + 0.5) / t
                let top = localZ(bridge.surfaceZ(alongY: worldY))
                let soffit = bridge.soffitZ(alongY: worldY).map { min(top - spandrel, localZ($0)) }
                return Column(deck: top, soffit: soffit, bed: (north..<south).contains(y) ? bedrock : street)
            }
        }

        func deck(atColumn y: Int) -> Int { columns[y + halfLength].deck }
        func soffit(atColumn y: Int) -> Int? { columns[y + halfLength].soffit }
        func bed(atColumn y: Int) -> Int { columns[y + halfLength].bed }

        /// Keep neighboring columns in one box wherever the quantized profile
        /// agrees. Stone courses can split these runs without filling the vault.
        fileprivate func deckRuns(from start: Int, to end: Int, _ body: (Int, Int, Int) -> Void) {
            var y = start
            while y < end {
                let top = deck(atColumn: y)
                var next = y + 1
                while next < end, deck(atColumn: next) == top { next += 1 }
                body(y, next - y, top)
                y = next
            }
        }

        fileprivate func vaultRuns(_ body: (Int, Int, Int, Int, Bool) -> Void) {
            var y = -halfLength
            while y < halfLength {
                let column = columns[y + halfLength]
                var end = y + 1
                while end < halfLength, columns[end + halfLength] == column { end += 1 }
                body(y, end - y, column.deck, column.soffit ?? column.bed, column.soffit != nil)
                y = end
            }
        }
    }

    private static let cobbles: [UInt32] = [0x92908A, 0xA19A92, 0x827E7A, 0xA9A095, 0x8C8580]
    private static let ashlar: [UInt32] = [0xB2A691, 0xA79A86, 0xBDB19C, 0x9E927F]
    private static let wetAshlar: UInt32 = 0x748076
    private static let coping: UInt32 = 0xD2C6AF
    private static let portalStone: [UInt32] = [0xE2D3BA, 0xBFA98B, 0xD9C6A9, 0xCCB89B]

    private static func hash(_ a: Int, _ b: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663)
        h ^= h >> 13
        h = h &* 0x5BD1E995
        return Int(h >> 7)
    }

    static func bridgeSpan(aboveWaterOnly: Bool = false) -> CityVoxelStack {
        let b = BridgeLayout.current
        let hl = b.halfLength, hw = b.halfWidth, face = hw + b.parapet
        let t = CityBridge.modelTexelsPerWorldUnit
        let relief = Int((CityBridge.portalRelief * t).rounded())
        let band = Int((CityBridge.portalBand * t).rounded())
        var stack = CityVoxelStack()

        // One cavity through the full width for each barrel, not a painted
        // arch over a solid deck. The pier and both springings reach bedrock.
        b.vaultRuns { y, depth, top, bed, vaulted in
            let underside = aboveWaterOnly ? max(0, bed) : bed
            stack.box(-face, y, underside, 2 * face, depth, top - underside, 0x776F63, material: .stone)
            for side in [-1, 1] {
                let x = side == -1 ? -face : face - 3
                for course in stride(from: b.foundation, to: top, by: 3) {
                    let low = max(course, underside), high = min(course + 3, top)
                    guard high > low else { continue }
                    var start = y
                    while start < y + depth {
                        let offset = ((course - b.foundation) / 3 & 1) * 4
                        let keyed = start + hl + offset
                        let width = min(8 - keyed % 8, y + depth - start)
                        let stone = high <= 2 ? wetAshlar : ashlar[hash(course, keyed / 8) % ashlar.count]
                        stack.box(x, start, low, 3, width, high - low, stone, material: .stone)
                        start += width
                    }
                }
                if vaulted {
                    // Proud archivolts expose a pale lip in front of the dark
                    // barrel. Their lower edge is the real vault silhouette.
                    let front = side == -1 ? x - relief : x
                    let height = min(band, top - underside - 1)
                    var start = y
                    while start < y + depth {
                        let key = start + hl
                        let run = min(6 - key % 6, y + depth - start)
                        let stone = portalStone[hash(key / 6, 19) % portalStone.count]
                        stack.box(front, start, underside, 3 + relief, run, height, stone, material: .stone)
                        start += run
                    }
                }
                stack.box(x, y, top - 2, 3, depth, 2, coping, material: .stone)
            }
        }

        // Mortar remains exposed in running-bond joints. Three-texel courses
        // follow the crown; no cobble or kerb is held at a flat pivot height.
        for (row, y) in stride(from: -hl, to: hl, by: 3).enumerated() {
            let threshold = y < -hl + 6 || y >= hl - 6
            let pitch = threshold ? 9 : 6
            b.deckRuns(from: y, to: min(hl, y + (threshold ? 3 : 2))) { startY, depth, top in
                var x = -hw - (row & 1) * (pitch / 2)
                var stone = 0
                while x < hw {
                    let start = max(-hw, x), end = min(hw, x + pitch - 1)
                    let tone = threshold ? ashlar[stone % ashlar.count] : cobbles[hash(row, stone) % cobbles.count]
                    stack.box(start, startY, top - 1, end - start, depth, 1, tone, material: .stone)
                    x += pitch
                    stone += 1
                }
            }
        }
        // A clear smooth-paved track on each edge reads separately from the
        // noisy carriageway cobbles and coincides with the walking lanes.
        let walk = Int((CityBridge.walkwayWidth * t).rounded())
        for y in stride(from: -hl, to: hl, by: 8) {
            b.deckRuns(from: y, to: min(y + 8, hl)) { start, depth, top in
                let stone: UInt32 = ((y + hl) / 8).isMultiple(of: 2) ? 0xBBAE9D : 0xADA397
                for x in [-hw, hw - walk] {
                    stack.box(x, start, top - 1, walk, depth, 1, stone, material: .stone)
                }
                for x in [-hw + walk, hw - walk - 2] {
                    stack.box(x, start, top - 1, 2, depth, 1, coping, material: .stone)
                }
            }
        }

        // Tangent-facing cutwaters taper in plan and elevation, both founded
        // at the same submerged bed as the pier. A moss course marks water.
        let shoulder = min(b.deck(atColumn: b.pierCentre) - 4, Int((CityBridge.cutwaterRise * t).rounded()))
        let footing = aboveWaterOnly ? 0 : b.foundation
        for k in 0..<b.cutwater {
            let half = max(1, b.pierHalf * (b.cutwater - k) / b.cutwater)
            let top = shoulder - k * (shoulder - 3) / b.cutwater
            for side in [-1, 1] {
                let x = side == 1 ? face + k : -face - k - 1
                let y = b.pierCentre - half - side * k / 4
                let stone: UInt32 = side == 1 ? 0xC0AA8D : 0xAA947D
                stack.box(x, y, footing, 1, 2 * half, top - footing, stone, material: .stone)
                stack.box(x, y, max(-1, footing), 1, 2 * half, aboveWaterOnly ? 3 : 4, wetAshlar, material: .stone)
                stack.box(x, y, top - 2, 1, 2 * half, 2, coping, material: .stone)
            }
        }
        return stack
    }

    /// Side-local X, but the same world-Y profile and vertical pivot as the span.
    static func bridgeParapet() -> CityVoxelStack {
        let b = BridgeLayout.current
        let hl = b.halfLength, p = b.parapet, x = -p / 2
        var stack = CityVoxelStack()
        b.deckRuns(from: -hl, to: hl) { y, depth, z in
            for course in 0..<2 {
                var start = y
                while start < y + depth {
                    let key = start + hl + course * 4
                    let run = min(y + depth - start, 8 - key % 8)
                    stack.box(x, start, z + course * 2, p, run, 2, ashlar[hash(course, key / 8) % ashlar.count],
                              material: .stone)
                    start += run
                }
            }
            stack.box(x - 1, y, z + 4, p + 2, depth, 1, coping, material: .stone)
            stack.box(-1, y, z + 7, 2, depth, 1, woodEdge, material: .wood)
        }
        for post in stride(from: -hl + 9, to: hl - 9, by: 12) where abs(post - b.pierCentre) > 8 {
            stack.box(-1, post, b.deck(atColumn: post) + 5, 2, 2, 2, endGrain, material: .wood)
        }
        let top = parapetTopTexels
        for centre in [-hl + 6, b.pierCentre, hl - 6] {
            let z = b.deck(atColumn: centre)
            b.deckRuns(from: centre - 5, to: centre + 5) { y, depth, deckZ in
                stack.box(x - 1, y, deckZ, p + 2, depth, z + top - 1 - deckZ, 0xBDB19C, material: .stone)
            }
            stack.box(x - 2, centre - 6, z + top - 1, p + 4, 12, 1, 0xD8CCB5, material: .stone)
        }
        return stack
    }

    /// One union on the actual receiver; no dark seams where the parapets,
    /// lanterns and stone overlap along the same incident rays.
    static func bridgeWaterCaster() -> CityVoxelStack {
        let deck = CityBridge.deck
        let water = CityWaterline.surfaceZ
        let t = Float(CityBridge.modelTexelsPerWorldUnit)
        let parapet = bridgeParapet()
        var stack = bridgeSpan()
        for socket in CityBridge.lampSockets {
            stack.add(parapet, at: SIMD3((socket.x - Float(deck.midX)) * t, 0, 0), reversed: false)
        }
        stack.magnify(by: Float(CityBridge.modelScale))
        let lantern = lantern(emission: 0)
        let density = Float(CityScale.groundTexelsPerWorldUnit)
        for socket in CityBridge.lampSockets {
            stack.add(lantern, at: SIMD3(socket.x - Float(deck.midX), socket.y - Float(deck.midY),
                                        Float(CityBridge.lampBaseZ - water)) * density, reversed: false)
        }
        return stack
    }

    /// Pilaster cap height above the deck, where the lamps stand.
    static let parapetTopTexels = 10
}

import CoreGraphics
import SwiftUI

/// One voxel relief model: a finite variant whose key, footprint and
/// height are known before it is built, so culling and depth boxes never
/// rasterize anything.
protocol CityTerrainStamp {
    /// Stamp texel size multiplier passed to `drawVoxel`.
    static var scale: CGFloat { get }
    var key: String { get }
    /// Largest ground half extent of the model, in world units.
    var halfExtent: CGFloat { get }
    /// Top of the model, in world units.
    var height: CGFloat { get }
    func bricks() -> [CityVoxelTerrain.Brick]
}

extension CityTerrainStamp {
    func build() -> CityVoxelStack { CityVoxelTerrain.stack(bricks()) }
}

/// Voxel relief for the `.voxel` style. The far-rim massifs replace the
/// rock PNGs of the ground plate, and the interior knolls (hidden in the
/// plate under the meadow texture) stand as low terraced mounds. Both are
/// heightfields of 2-texel columns, depth-sorted in the live queue and lit
/// per frame by `CityPixelLighting`.
enum CityVoxelTerrain {
    /// One authored box in model texels, kept so tests can scan colours.
    struct Brick: Equatable, Sendable {
        let x: Int, y: Int, z: Int
        let w: Int, d: Int, h: Int
        let color: UInt32
        let material: CityVoxelMaterial
    }

    static func stack(_ bricks: [Brick]) -> CityVoxelStack {
        var stack = CityVoxelStack()
        for b in bricks {
            stack.box(b.x, b.y, b.z, b.w, b.d, b.h, b.color, material: b.material)
        }
        return stack
    }

    static let snowTop: UInt32 = 0xF3F2EC
    static let snowRiser: UInt32 = 0xDDE2E8
    static let snowColors: Set<UInt32> = [snowTop, snowRiser]

    // MARK: Massifs

    /// A rim peak at stamp scale 4 (9 texels per world unit). The footprint
    /// is floored to half world units within the `.terrain` square
    /// (radius + 1) occupancy reserves; `tall` picks the steeper of two
    /// height-to-footprint profiles.
    struct Massif: CityTerrainStamp, Hashable, Sendable {
        static let scale: CGFloat = 4
        static let texelsPerUnit = CityScale.groundTexelsPerWorldUnit / scale
        static let radiusClasses = 3...16
        static let seeds = 3
        static let tallRatio: CGFloat = 2.0

        let radiusClass: Int
        let tall: Bool
        let seed: Int

        init(radius: CGFloat, height: CGFloat, seed: Int) {
            radiusClass = min(Self.radiusClasses.upperBound,
                              max(Self.radiusClasses.lowerBound, Int(((radius + 1) * 2).rounded(.down))))
            tall = height >= (radius + 1) * Self.tallRatio
            self.seed = abs(seed) % Self.seeds
        }

        init(radiusClass: Int, tall: Bool, seed: Int) {
            self.radiusClass = radiusClass
            self.tall = tall
            self.seed = seed
        }

        static var all: [Massif] {
            radiusClasses.flatMap { rc in
                [false, true].flatMap { tall in (0..<seeds).map { Massif(radiusClass: rc, tall: tall, seed: $0) } }
            }
        }

        var key: String { "terrain.massif.\(radiusClass).\(tall ? 1 : 0).\(seed)" }
        var halfExtent: CGFloat { CGFloat(radiusTexels) / Self.texelsPerUnit }
        var height: CGFloat { CGFloat(heightTexels) / Self.texelsPerUnit }
        var radiusTexels: Int { radiusClass * Int(Self.texelsPerUnit) / 2 }
        var heightTexels: Int { radiusTexels * (tall ? 45 : 36) / 20 }
        /// Snow lies only on ledges at or above this texel height; low
        /// foothill peaks stay bare.
        var snowLine: Int? { heightTexels >= 40 ? heightTexels * 16 / 25 : nil }
        var grassLine: Int { heightTexels * 6 / 25 }

        func bricks() -> [Brick] { CityVoxelTerrain.massifBricks(self) }
    }

    struct Peak {
        let massif: Massif
        let x: CGFloat
        let y: CGFloat
        let angle: Int
    }

    /// The companion summit first: it paints behind its main peak.
    static func peaks(of mountain: CitySceneStaticPaths.Mountain) -> [Peak] {
        let h = hash(Int((mountain.x * 64).rounded()), Int((mountain.y * 64).rounded()), 7)
        return [
            Peak(massif: Massif(radius: mountain.companionRadius, height: mountain.companionHeight, seed: h >> 3),
                 x: mountain.companionX, y: mountain.companionY, angle: ((h >> 7) & 3) * 4),
            Peak(massif: Massif(radius: mountain.radius, height: mountain.height, seed: h),
                 x: mountain.x, y: mountain.y, angle: ((h >> 5) & 3) * 4),
        ]
    }

    private static let grassTops: [UInt32] = [0x8E9C62, 0x86955A, 0x95A169]
    private static let mossRisers: [UInt32] = [0x6B7346, 0x5E663F]
    private static let strata: [(UInt32, CityVoxelMaterial)] = [
        (0x8E877C, .stone), (0x837D73, .stone), (0x6E6D70, .slate), (0x978F83, .stone), (0x7A746C, .slate),
    ]
    private static let rockTops: [UInt32] = [0xA7A296, 0x9C978B, 0xB0AA9D]

    static func massifBricks(_ m: Massif) -> [Brick] {
        let r = m.radiusTexels, top = m.heightTexels, cell = 2
        let n = r * 2 / cell
        let s = m.seed
        let lobes = Double([3, 4, 5][s])
        let phase = Double(s) * 2.1 + 0.4
        // Summit, two shoulders along a crooked ridge: (u, v, height, reach).
        let summits: [(Double, Double, Double, Double)] = [
            [(-0.12, 0.02, 1, 0.92), (0.30, -0.28, 0.70, 0.58), (-0.40, 0.42, 0.52, 0.48)],
            [(0.04, -0.10, 1, 0.94), (-0.38, -0.26, 0.66, 0.56), (0.36, 0.30, 0.56, 0.50)],
            [(-0.04, -0.14, 1, 0.90), (-0.30, 0.34, 0.74, 0.58), (0.40, -0.06, 0.48, 0.46)],
        ][s]
        let step = max(4, top / 8)
        var heights = [Int](repeating: 0, count: n * n)
        for j in 0..<n {
            for i in 0..<n {
                let u = (Double(i) + 0.5) / Double(n) * 2 - 1
                let v = (Double(j) + 0.5) / Double(n) * 2 - 1
                var mass = 0.0
                for (index, summit) in summits.enumerated() {
                    let du = u - summit.0, dv = v - summit.1
                    var reach = summit.3
                    if index == 0 {
                        let theta = atan2(dv, du)
                        reach *= 1 + 0.09 * cos(lobes * theta + phase) + 0.04 * cos((2 * lobes + 1) * theta - phase)
                    }
                    // A squircle keeps ledges running along the voxel axes,
                    // so risers read as faces instead of 2-texel stairs.
                    let distance = pow(pow(abs(du), 2.8) + pow(abs(dv), 2.8), 1 / 2.8)
                    mass = max(mass, summit.2 * pow(max(0, 1 - distance / reach), 0.95))
                }
                let rim = hypot(u, v)
                let apron = rim < 0.97 ? min(0.12, (0.97 - rim) * 0.8) : 0
                // Two noise octaves wander the ledges into crags while
                // neighbouring columns stay on one coherent terrace.
                let craggy = mass > apron
                    ? 0.10 * valueNoise(u * 3.2, v * 3.2, s) + 0.03 * valueNoise(u * 7.5, v * 7.5, s + 3)
                    : 0
                let raw = max(mass + craggy, apron) * Double(top)
                heights[j * n + i] = max(0, min(top, Int(raw / Double(step)) * step))
            }
        }
        let relief = Relief(n: n, cell: cell, origin: -r, heights: heights)
        let snowLine = m.snowLine ?? Int.max
        let grassLine = m.grassLine
        var bricks = relief.bricks(
            cap: { i, j, h in
                let tone = hash(i / 3, j / 3, s + 11)
                if let line = m.snowLine, h - 2 >= line + tone % step {
                    return Relief.Cap(color: snowTop, material: .matte, thickness: 2)
                }
                if h <= grassLine { return Relief.Cap(color: grassTops[tone % 3], material: .foliage, thickness: 1) }
                if tone % 7 == 0 { return Relief.Cap(color: 0x8C9A5C, material: .foliage, thickness: 1) }
                return Relief.Cap(color: rockTops[tone % 3], material: .stone, thickness: 1)
            },
            riser: { z in
                if z >= snowLine {
                    let band = (z - snowLine) / 5
                    return Relief.Band(color: band % 4 == 3 ? 0x9EA3AE : snowRiser,
                                       material: band % 4 == 3 ? .slate : .matte,
                                       top: snowLine + (band + 1) * 5)
                }
                if z < grassLine {
                    return Relief.Band(color: mossRisers[(z / 3) % 2], material: .foliage,
                                       top: min(grassLine, (z / 3 + 1) * 3))
                }
                let band = (z - grassLine) / 6
                let layer = strata[hash(band, s, 3) % strata.count]
                return Relief.Band(color: layer.0, material: layer.1, top: min(snowLine, grassLine + (band + 1) * 6))
            }
        )
        // Scree and grass tufts on the foothill ledges, inside the footprint.
        for j in 0..<n {
            for i in 0..<n {
                let h = heights[j * n + i]
                guard h > 0, h <= grassLine + step else { continue }
                let roll = hash(i, j, s + 5)
                let x = -r + i * cell, y = -r + j * cell
                if roll % 9 == 0 {
                    let color: UInt32 = roll % 2 == 0 ? 0x9C978C : 0x878278
                    bricks.append(Brick(x: x, y: y, z: h, w: 1 + roll / 9 % 2, d: 1, h: 1 + roll / 18 % 2,
                                        color: color, material: .stone))
                } else if roll % 13 == 0 {
                    bricks.append(Brick(x: x + 1, y: y, z: h, w: 1, d: 1, h: 1, color: 0x6F8240, material: .foliage))
                }
            }
        }
        return bricks
    }

    // MARK: Knolls

    /// A low meadow mound at stamp scale 2 (18 texels per world unit):
    /// three nested grass terraces, about a world unit tall.
    struct Knoll: CityTerrainStamp, Hashable, Sendable {
        static let scale: CGFloat = 2
        static let texelsPerUnit = CityScale.groundTexelsPerWorldUnit / scale
        static let radiusClasses = 4...13
        static let seeds = 3
        static let tiers = 3

        let radiusClass: Int
        let seed: Int

        init(radius: CGFloat, seed: Int) {
            radiusClass = min(Self.radiusClasses.upperBound,
                              max(Self.radiusClasses.lowerBound, Int((radius * 2).rounded(.down))))
            self.seed = abs(seed) % Self.seeds
        }

        init(radiusClass: Int, seed: Int) {
            self.radiusClass = radiusClass
            self.seed = seed
        }

        init(hill: CitySceneStaticPaths.Hill) {
            self.init(radius: hill.radius,
                      seed: CityVoxelTerrain.hash(Int((hill.x * 64).rounded()), Int((hill.y * 64).rounded()), 13))
        }

        static var all: [Knoll] {
            radiusClasses.flatMap { rc in (0..<seeds).map { Knoll(radiusClass: rc, seed: $0) } }
        }

        var key: String { "terrain.knoll.\(radiusClass).\(seed)" }
        var halfExtent: CGFloat { CGFloat(radiusTexels) / Self.texelsPerUnit }
        var height: CGFloat { CGFloat(heightTexels) / Self.texelsPerUnit }
        var radiusTexels: Int { radiusClass * Int(Self.texelsPerUnit) / 2 }
        var tierTexels: Int { [6, 7, 6][seed] }
        var heightTexels: Int { tierTexels * Self.tiers }

        func bricks() -> [Brick] { CityVoxelTerrain.knollBricks(self) }
    }

    private static let knollTops: [UInt32] = [0x97A57B, 0x8D9E70, 0x849766]
    private static let flowers: [UInt32] = [0xF4EEDC, 0xE9A2B5, 0xF2CF5B]

    static func knollBricks(_ k: Knoll) -> [Brick] {
        let r = k.radiusTexels, tier = k.tierTexels, cell = 2
        let n = r * 2 / cell
        let s = k.seed
        let phase = Double(s) * 1.7 + 0.3
        // Upper terraces drift toward the far corner so the camera-facing
        // risers stay broad.
        let reach = [0.95, 0.64, 0.34]
        let drift = [(0.0, 0.0), (-0.07 - 0.02 * Double(s), -0.04), (-0.12, -0.10 + 0.03 * Double(s))]
        var heights = [Int](repeating: 0, count: n * n)
        for j in 0..<n {
            for i in 0..<n {
                let u = (Double(i) + 0.5) / Double(n) * 2 - 1
                let v = (Double(j) + 0.5) / Double(n) * 2 - 1
                let jitter = Double(hash(i / 2, j / 2, s + 21) % 100) / 100 * 0.04
                var level = 0
                for t in 0..<Knoll.tiers {
                    let du = u - drift[t].0, dv = v - drift[t].1
                    let theta = atan2(dv, du)
                    let wobble = 1 + 0.08 * cos(3 * theta + phase + Double(t)) + 0.05 * cos(5 * theta - phase)
                    if hypot(du, dv) + jitter < reach[t] * wobble { level = t + 1 } else { break }
                }
                heights[j * n + i] = level * tier
            }
        }
        let relief = Relief(n: n, cell: cell, origin: -r, heights: heights)
        var bricks = relief.bricks(
            cap: { _, _, h in Relief.Cap(color: knollTops[max(0, h / tier - 1)], material: .foliage, thickness: 1) },
            riser: { z in
                let base = z / tier * tier
                return z - base < 2
                    ? Relief.Band(color: 0x6B6248, material: .matte, top: base + 2)
                    : Relief.Band(color: 0x74814C, material: .foliage, top: base + tier)
            }
        )
        for j in 0..<n {
            for i in 0..<n {
                let h = heights[j * n + i]
                guard h > 0 else { continue }
                let roll = hash(i, j, s + 31)
                let x = -r + i * cell, y = -r + j * cell
                if roll % 97 == 0 {
                    bricks.append(Brick(x: x, y: y + 1, z: h, w: 1, d: 1, h: 1,
                                        color: flowers[roll / 97 % 3], material: .matte))
                } else if roll % 151 == 0 {
                    bricks.append(Brick(x: x, y: y, z: h, w: 2, d: 1, h: 1, color: 0xA49E92, material: .stone))
                }
            }
        }
        return bricks
    }

    // MARK: Hill placement

    /// Every registered feature a knoll must not touch: infrastructure,
    /// plots, nature, camps, activities, props, parked cars and terrain
    /// already claimed (mountains, the titan, earlier knolls).
    static let hillBlockers = Set(CityOccupancy.Tag.allCases)
    static let hillMargin: CGFloat = 0.5
    static let hillShoreMargin: CGFloat = 1.5

    static func hillFootprint(_ hill: CitySceneStaticPaths.Hill) -> CGRect {
        CGRect(x: hill.x - hill.radius, y: hill.y - hill.radius, width: hill.radius * 2, height: hill.radius * 2)
    }

    static func hillIsClear(_ hill: CitySceneStaticPaths.Hill, occupancy: CityOccupancy) -> Bool {
        let rect = hillFootprint(hill)
        return occupancy.isClear(rect: rect.insetBy(dx: -hillMargin, dy: -hillMargin), blockedBy: hillBlockers)
            && !occupancy.touchesWater(rect, margin: hillShoreMargin)
    }

    /// Placement audit: knolls overlapping roads, plots, lots, the river,
    /// the bridge, campgrounds or activities.
    static func auditHills(staticPaths: CitySceneStaticPaths) -> Int {
        let tags: Set<CityOccupancy.Tag> = [
            .road, .avenue, .intersection, .plot, .plotCore, .parkingLot, .parkingDriveway, .parkingStall,
            .bridge, .campground, .campClearing, .activity, .river,
        ]
        var violations = 0
        for hill in staticPaths.hills {
            let rect = hillFootprint(hill)
            for footprint in staticPaths.occupancy.footprints where tags.contains(footprint.tag) && footprint.rect.intersects(rect) {
                violations += 1
                print("placement-audit VIOLATION: hill@\(hill.x),\(hill.y) vs \(footprint.tag.rawValue) rect \(footprint.rect)")
            }
            for polygon in staticPaths.occupancy.polygons where tags.contains(polygon.tag) && polygon.intersects(rect: rect) {
                violations += 1
                print("placement-audit VIOLATION: hill@\(hill.x),\(hill.y) touches the \(polygon.tag.rawValue) polygon")
            }
        }
        print("placement-audit: \(staticPaths.hills.count) hills, violations=\(violations)")
        return violations
    }

    /// Smooth lattice noise in -1...1, one cell per unit of `u`/`v`.
    private static func valueNoise(_ u: Double, _ v: Double, _ seed: Int) -> Double {
        let iu = Int(u.rounded(.down)), iv = Int(v.rounded(.down))
        let fu = u - Double(iu), fv = v - Double(iv)
        let su = fu * fu * (3 - 2 * fu), sv = fv * fv * (3 - 2 * fv)
        func corner(_ a: Int, _ b: Int) -> Double { Double(hash(a, b, seed + 41)) / 32_767.5 - 1 }
        let top = corner(iu, iv) + (corner(iu + 1, iv) - corner(iu, iv)) * su
        let bottom = corner(iu, iv + 1) + (corner(iu + 1, iv + 1) - corner(iu, iv + 1)) * su
        return top + (bottom - top) * sv
    }

    static func hash(_ a: Int, _ b: Int, _ c: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663 ^ c &* 83_492_791)
        h ^= h >> 13
        h = h &* 0x5BD1E995
        h ^= h >> 15
        return Int(h & 0xFFFF)
    }
}

/// Square grid of `cell`-texel columns centred on the stamp pivot.
private struct Relief {
    struct Cap: Equatable {
        let color: UInt32
        let material: CityVoxelMaterial
        let thickness: Int
    }

    struct Band {
        let color: UInt32
        let material: CityVoxelMaterial
        /// Exclusive top of the band; always above the queried height.
        let top: Int
    }

    let n: Int
    let cell: Int
    let origin: Int
    let heights: [Int]

    func height(_ i: Int, _ j: Int) -> Int {
        i >= 0 && i < n && j >= 0 && j < n ? heights[j * n + i] : 0
    }

    /// A column below its lowest neighbour is buried on every side and
    /// casts no shadow onto open ground, so it starts there.
    private func floor(_ i: Int, _ j: Int) -> Int {
        min(height(i + 1, j), height(i - 1, j), height(i, j + 1), height(i, j - 1))
    }

    /// Runs of equal height and cap merge along x; risers split into the
    /// banded strata `riser` names, then the cap closes the column.
    func bricks(cap: (Int, Int, Int) -> Cap, riser: (Int) -> Band) -> [CityVoxelTerrain.Brick] {
        var out: [CityVoxelTerrain.Brick] = []
        for j in 0..<n {
            var i = 0
            while i < n {
                let h = height(i, j)
                guard h > 0 else {
                    i += 1
                    continue
                }
                let top = cap(i, j, h)
                var end = i + 1
                var low = floor(i, j)
                while end < n, height(end, j) == h, cap(end, j, h) == top {
                    low = min(low, floor(end, j))
                    end += 1
                }
                let x = origin + i * cell, y = origin + j * cell, w = (end - i) * cell
                let capBase = max(0, h - top.thickness)
                var z = min(low, capBase)
                while z < capBase {
                    let band = riser(z)
                    let bandTop = min(band.top, capBase)
                    out.append(.init(x: x, y: y, z: z, w: w, d: cell, h: bandTop - z, color: band.color, material: band.material))
                    z = bandTop
                }
                out.append(.init(x: x, y: y, z: capBase, w: w, d: cell, h: h - capBase, color: top.color, material: top.material))
                i = end
            }
        }
        return out
    }
}

extension CityRenderer {
    /// Rim massifs and meadow knolls as depth-sorted voxel stamps with
    /// grounded shadows (voxel style only; sprites paint them in the plate).
    func enqueueVoxelTerrain(queue: inout CityLiveQueue, plan: CityRenderPlan, lighting: CityLighting.Sample) {
        guard voxelFrame != nil else { return }
        let caster = shadowPainter(lighting)
        let visible = plan.visibleRect
        let ground = staticPaths.ground
        func enqueue<Stamp: CityTerrainStamp>(_ stamp: Stamp, id: String, x: CGFloat, y: CGFloat, angle: Int,
                                              sortBias: CGFloat) {
            let box = CityWorldBox.around(x: x, y: y, radius: stamp.halfExtent, z1: stamp.height)
            let bounds = box.projectedBounds.insetBy(dx: -2, dy: -2)
            let reach = stamp.height * IsoProjection.fz * 2
            guard visible.intersects(bounds.insetBy(dx: -reach, dy: -reach)) else { return }
            let foot = IsoProjection.project(x, y, 0)
            queue.shadows.add { ctx in
                // Rim massifs stand close to the plate edge: keep their long
                // shadows on the ground, never on the sky past it.
                var grounded = ctx
                grounded.clip(to: ground)
                caster.drawVoxel(context: &grounded, key: stamp.key, at: foot, angle: angle, scale: Stamp.scale,
                                 build: stamp.build)
            }
            guard visible.intersects(bounds) else { return }
            queue.enqueue(CitySceneEntity(
                id: id, layer: .world, anchor: CityWorldAnchor(x: x, y: y, z: 0),
                sortKey: box.centroidKey + sortBias, box: box, screenBounds: bounds, projectedVisualBounds: bounds
            )) { [self] ctx in
                drawVoxel(context: &ctx, key: stamp.key, at: foot, angle: angle, scale: Stamp.scale,
                          nearbyLights: false, build: stamp.build)
            }
        }
        for (index, mountain) in staticPaths.mountains.enumerated() {
            for (rank, peak) in CityVoxelTerrain.peaks(of: mountain).enumerated() {
                enqueue(peak.massif, id: "terrain-massif-\(index)-\(rank)", x: peak.x, y: peak.y, angle: peak.angle,
                        sortBias: CGFloat(rank) * 0.01)
            }
        }
        for (index, hill) in staticPaths.hills.enumerated() {
            let knoll = CityVoxelTerrain.Knoll(hill: hill)
            enqueue(knoll, id: "terrain-knoll-\(index)", x: hill.x, y: hill.y, angle: (knoll.seed & 1) * 4, sortBias: 0)
        }
    }
}

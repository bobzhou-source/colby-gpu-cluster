import SwiftUI

/// Deterministic shoreline scatter for the recessed river: boulders and reed
/// tufts at the foot of the banks, plus the river island's boulder, reeds and
/// picnic lantern. Positions depend only on the authored river, so every
/// scenario shares them.
enum CityShoreline {
    struct Feature: Sendable, Equatable {
        enum Kind: Sendable, Equatable { case boulder, reeds, lantern }
        let kind: Kind
        let x: CGFloat
        let y: CGFloat
        /// Ground the feature stands on: the water surface, a bank bevel or
        /// the island's sand step.
        let z: CGFloat
        let variant: Int

        var radius: CGFloat {
            switch kind {
            case .boulder: 0.38
            case .reeds: 0.3
            case .lantern: 0.5
            }
        }

        var height: CGFloat {
            switch kind {
            case .boulder: 0.5
            case .reeds: 0.95
            case .lantern: 0.9
            }
        }

        var box: CityWorldBox { .around(x: x, y: y, radius: radius, z0: z, z1: z + height) }
    }

    /// Lateral run of the camera-side sand bevel, from the bank lip at z = 0
    /// down to the water surface.
    static let bevelRun: CGFloat = 2

    /// Nothing is scattered inside this distance of the dock or its mooring.
    static let ferryDockClearance: CGFloat = 6

    /// Flow range where the ferry swings across to the camera-side bank.
    static let ferryApproach: ClosedRange<CGFloat> = 0.15...0.41

    static func isClear(x: CGFloat, y: CGFloat, radius: CGFloat) -> Bool {
        if CityBridge.natureClearance.insetBy(dx: -radius - 0.6, dy: -radius - 0.6).contains(CGPoint(x: x, y: y)) {
            return false
        }
        let dock = CityVehicleSystem.ferryDock
        for point in [dock.anchor, dock.mooring] where hypot(point.x - x, point.y - y) < ferryDockClearance + radius {
            return false
        }
        return true
    }

    static let islandMid = (CityScape.riverIslandRange.lowerBound + CityScape.riverIslandRange.upperBound) / 2

    /// The island's picnic lantern stands on the turf between its trees.
    static let islandLantern: Feature = {
        let p = CityScape.riverPoint(islandMid + 0.004, lateral: CityScape.riverIslandLateral + 0.5)
        return Feature(kind: .lantern, x: p.x, y: p.y, z: 0, variant: 0)
    }()

    static let features: [Feature] = {
        var result: [Feature] = []
        for station in CityRiverLife.stations where station.s > 0.03 && station.s < 0.97 {
            let hash = station.hash >> 20
            let west = -CityScape.riverHalfWidth(station.s)
            let east = CityScape.riverHalfWidth(station.s) + CityScape.riverLagoonBulge(station.s)
            let variant = Int((hash >> 4) % 3)
            let candidate: (Feature.Kind, CGFloat, CGFloat)?
            switch hash % 7 {
            case 0: candidate = (.boulder, west + 0.45, CityWaterline.surfaceZ)
            case 1: candidate = (.reeds, west + 0.55, CityWaterline.surfaceZ)
            case 2: candidate = ferryApproach.contains(station.s) ? nil : (.reeds, east - bevelRun - 0.3, CityWaterline.surfaceZ)
            case 3: candidate = ferryApproach.contains(station.s) ? nil : (.boulder, east - bevelRun / 2, CityWaterline.surfaceZ / 2)
            default: candidate = nil
            }
            guard let (kind, lateral, z) = candidate else { continue }
            let p = CityScape.riverPoint(station.s, lateral: lateral)
            let feature = Feature(kind: kind, x: p.x, y: p.y, z: z, variant: variant)
            guard isClear(x: p.x, y: p.y, radius: feature.radius) else { continue }
            result.append(feature)
        }
        // River island: reeds in the shallows off both tips, a boulder on the
        // camera-side sand step, and the picnic lantern on the turf.
        let range = CityScape.riverIslandRange
        let lateral = CityScape.riverIslandLateral
        let tip = (islandSandStep + 0.5) / riverYPerS
        for (index, s) in [range.lowerBound - tip, range.upperBound + tip].enumerated() {
            let p = CityScape.riverPoint(s, lateral: lateral)
            result.append(Feature(kind: .reeds, x: p.x, y: p.y, z: CityWaterline.surfaceZ, variant: index))
        }
        let boulderS = islandMid - 0.02
        let boulder = CityScape.riverPoint(boulderS, lateral: lateral + CityScape.riverIslandHalfLens(boulderS) + 0.35)
        result.append(Feature(kind: .boulder, x: boulder.x, y: boulder.y, z: islandSandTopZ, variant: 2))
        result.append(islandLantern)
        return result
    }()

    // MARK: Island banks

    /// The island climbs from the water in three steps: a wet sand apron,
    /// a soil terrace and the turf crown at meadow height.
    static let islandSandStep: CGFloat = 0.9
    /// `CityScape.riverCenter` advances 112 world units of y per unit of s.
    private static let riverYPerS: CGFloat = 112
    static let islandSoilStep: CGFloat = 0.45
    static let islandSandTopZ: CGFloat = -0.40
    static let islandSoilTopZ: CGFloat = -0.14

    /// Closed lens around the island, widened by `expand` world units in
    /// every direction, at height `z` (projected).
    static func islandLens(expand: CGFloat, z: CGFloat) -> Path {
        let range = CityScape.riverIslandRange
        let mid = (range.lowerBound + range.upperBound) / 2
        let span = (range.upperBound - range.lowerBound) / 2 + expand / riverYPerS
        let half = 2.5 + expand
        let samples = 32
        var west: [CGPoint] = [], east: [CGPoint] = []
        for index in 0...samples {
            let t = CGFloat(index) / CGFloat(samples)
            let s = mid - span + 2 * span * t
            let width = half * sin(.pi * t)
            let a = CityScape.riverPoint(s, lateral: CityScape.riverIslandLateral - width)
            let b = CityScape.riverPoint(s, lateral: CityScape.riverIslandLateral + width)
            west.append(IsoProjection.project(a.x, a.y, z))
            east.append(IsoProjection.project(b.x, b.y, z))
        }
        var path = Path()
        path.addLines(west + east.reversed())
        path.closeSubpath()
        return path
    }

    // MARK: Models (36 texels per world unit)

    private static func hash(_ a: Int, _ b: Int, _ c: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663 ^ c &* 83_492_791)
        h ^= h >> 13
        h = h &* 0x5BD1E995
        return Int(h >> 9)
    }

    private static let granite: [UInt32] = [0x7D8088, 0x8A8C92, 0x6F727B, 0x959690]
    private static let moss: [UInt32] = [0x6E8A4E, 0x7E9A57, 0x5F7B47]

    /// A rounded granite boulder with a mossy crown; the lower courses are
    /// wet-darkened so it reads as standing in the shallows.
    static func boulder(variant: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let radii = [(11, 9, 16), (9, 8, 13), (12, 8, 12)][variant % 3]
        let rx = radii.0, ry = radii.1, height = radii.2
        let layers = 6
        for layer in 0..<layers {
            let t = (CGFloat(layer) + 0.5) / CGFloat(layers)
            let taper = (1 - t * t).squareRoot() * 0.9 + 0.1
            let hx = max(2, Int((CGFloat(rx) * taper).rounded()))
            let hy = max(2, Int((CGFloat(ry) * taper).rounded()))
            let z0 = height * layer / layers, z1 = height * (layer + 1) / layers
            let lean = layer / 3 - 1
            for column in -hx..<hx {
                let u = (CGFloat(column) + 0.5) / CGFloat(hx)
                let reach = Int((CGFloat(hy) * (1 - u * u * 0.55)).rounded())
                guard reach > 0 else { continue }
                let n = hash(column, layer, variant)
                var color = granite[n % granite.count]
                if layer == 0 { color = 0x5A5E68 }
                if layer == layers - 1 || (layer == layers - 2 && n % 3 == 0) { color = moss[n % moss.count] }
                stack.box(column + lean, -reach, z0, 1, 2 * reach, z1 - z0, color, material: layer >= layers - 2 ? .foliage : .stone)
            }
        }
        return stack
    }

    private static let reedGreens: [UInt32] = [0x6F8F45, 0x86A052, 0x5D7A3D, 0x98A85A]

    /// A tuft of reeds: bent stalks of mixed height, a few with brown
    /// cattail heads, rooted in a dark clump at the waterline.
    static func reeds(variant: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-6, -5, 0, 12, 10, 2, 0x4F6236, material: .foliage)
        let count = 11 + variant * 2
        for index in 0..<count {
            let n = hash(index, variant, 7)
            let x = n % 13 - 6, y = (n >> 4) % 11 - 5
            let height = 18 + (n >> 8) % 16
            let color = reedGreens[(n >> 12) % reedGreens.count]
            let bend = (n >> 14) % 3 - 1
            let knee = height * 2 / 3
            stack.box(x, y, 1, 1, 1, knee, color, material: .foliage)
            stack.box(x + bend, y, 1 + knee, 1, 1, height - knee, color, material: .foliage)
            if (n >> 16) % 3 == 0 {
                stack.box(x + bend, y, 1 + height - 1, 1, 1, 4, 0x7A4E2C, material: .matte)
            }
        }
        return stack
    }

    static let lanternGlassZ = 22
    static let lanternLightColor: UInt32 = 0xFFC779

    /// Picnic spot: a checked blanket, a wicker basket and a brass lantern
    /// hung from a short shepherd's crook.
    static func picnicLantern(emission: UInt8) -> CityVoxelStack {
        var stack = CityVoxelStack()
        for cx in 0..<4 {
            for cy in 0..<3 {
                let color: UInt32 = (cx + cy) % 2 == 0 ? 0xC4564A : 0xF1E6D2
                stack.box(-14 + cx * 5, -2 + cy * 5, 0, 5, 5, 1, color, material: .matte)
            }
        }
        stack.box(-10, 1, 1, 6, 4, 4, 0xA77B46, material: .wood)
        stack.box(-10, 1, 5, 6, 4, 1, 0x8C6236, material: .wood)
        stack.box(-8, 2, 6, 2, 2, 2, 0x8C6236, material: .wood)
        // Crook: iron post, arm towards the blanket, lantern hanging free.
        stack.box(8, -6, 0, 3, 3, 1, 0x4A4650, material: .metal)
        stack.box(9, -5, 1, 1, 1, 31, 0x2F2C35, material: .metal)
        stack.box(5, -5, 31, 5, 1, 1, 0x2F2C35, material: .metal)
        stack.box(5, -5, 28, 1, 1, 3, 0x2F2C35, material: .metal)
        let glass = lanternGlassZ
        stack.box(3, -7, glass - 1, 5, 5, 1, 0xB98A3E, material: .metal)
        stack.box(3, -7, glass, 5, 5, 5, 0xD28E50, material: .glass, emission: emission / 2)
        stack.box(4, -3, glass + 1, 3, 1, 3, lanternLightColor, material: .glass, emission: emission)
        stack.box(7, -6, glass + 1, 1, 3, 3, lanternLightColor, material: .glass, emission: emission)
        stack.box(3, -7, glass + 5, 5, 5, 1, 0xB98A3E, material: .metal)
        stack.box(4, -6, glass + 6, 3, 3, 1, 0x8C6A30, material: .metal)
        return stack
    }

    /// World position of the island lantern's flame.
    static var islandLanternLight: SIMD3<Float> {
        let t = CityScale.groundTexelsPerWorldUnit
        return SIMD3(Float(islandLantern.x + 5.5 / t), Float(islandLantern.y - 4.5 / t), Float(CGFloat(lanternGlassZ) + 2.5) / Float(t))
    }
}

extension CityRenderer {
    /// The island lantern burns from dusk to dawn.
    func gatherShoreLights(into field: CityVoxelFrame, visible: CGRect) {
        let lantern = CityShoreline.islandLantern
        guard field.sample.night > 0.2, visible.contains(IsoProjection.project(lantern.x, lantern.y)) else { return }
        field.emit(CityShoreline.islandLanternLight, CityShoreline.lanternLightColor, 4.2, 1.35)
    }

    func enqueueShoreline(queue: inout CityLiveQueue, visibleRect: CGRect, lighting: CityLighting.Sample) {
        guard let voxelFrame else { return }
        let caster = shadowPainter(lighting)
        let emissionStep = min(8, Int((voxelFrame.localIntensity * 8).rounded()))
        let texels = Float(CityScale.groundTexelsPerWorldUnit)
        for (index, feature) in CityShoreline.features.enumerated() {
            let box = feature.box
            let bounds = box.projectedBounds.insetBy(dx: -2, dy: -2)
            guard visibleRect.intersects(bounds) else { continue }
            let foot = IsoProjection.project(feature.x, feature.y, feature.z)
            let key: String
            let build: () -> CityVoxelStack
            let lights: [CityPixelLight]
            switch feature.kind {
            case .boulder:
                key = "shore.boulder.\(feature.variant)"
                build = { CityShoreline.boulder(variant: feature.variant) }
                lights = []
            case .reeds:
                key = "shore.reeds.\(feature.variant)"
                build = { CityShoreline.reeds(variant: feature.variant) }
                lights = []
            case .lantern:
                key = "shore.picnic.\(emissionStep)"
                build = { CityShoreline.picnicLantern(emission: UInt8(emissionStep * 30)) }
                lights = emissionStep > 0
                    ? [CityPixelLight(position: SIMD3(5.5, -4.5, Float(CityShoreline.lanternGlassZ) + 2.5),
                                      color: CityShoreline.lanternLightColor, radius: 2.4 * texels,
                                      intensity: Float(emissionStep) / 8)]
                    : []
            }
            if feature.kind != .reeds {
                queue.shadows.add { ctx in
                    caster.drawVoxel(context: &ctx, key: key, at: foot, surfaceZ: feature.z, build: build)
                }
            }
            queue.enqueue(CitySceneEntity(
                id: "shore-\(index)", layer: .world, anchor: CityWorldAnchor(x: feature.x, y: feature.y, z: feature.z),
                sortKey: box.centroidKey, box: box, screenBounds: bounds, projectedVisualBounds: bounds
            )) { [self] ctx in
                drawVoxel(context: &ctx, key: key, at: foot, surfaceZ: feature.z, extraLights: lights, build: build)
            }
        }
    }
}

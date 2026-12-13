import CoreGraphics
import Foundation
import SwiftUI

/// River craft authored at half scale and stamped at scale 2, bow along +X.
/// Every pivot sits on the waterline; nothing is modelled below it.
enum CityVoxelWatercraft {
    static let scale: CGFloat = 2
    static var texelsPerWorldUnit: CGFloat { CityScale.groundTexelsPerWorldUnit / scale }

    /// Bow lantern glass center, in model texels about the hull pivot.
    static let ferryLanternSocket = SIMD3<Float>(25.5, 0.5, 11.5)
    static let ferryLanternColor: UInt32 = 0xFFC171
    static let rowerFrameCount = 8

    private static let ink: UInt32 = 0x26262B
    private static let iron: UInt32 = 0x3A3A40
    private static let brass: UInt32 = 0xCBB477
    private static let hemp: UInt32 = 0xC9B48A
    private static let glass: UInt32 = 0x3E5F6E
    private static let litGlass: UInt32 = 0xFFC66E
    private static let skin: UInt32 = 0xE0B08A
    private static let hair: UInt32 = 0x4A3428

    // MARK: Ferry poses

    /// Stamp angle along the route: the hull points at the next route sample.
    static func ferryAngle(_ ferry: CityVehicle) -> Int {
        guard case let .ferry(ahead, _, _) = ferry.kind else { return 0 }
        return CityVoxelStack.angleStep(heading: atan2(ahead.y - ferry.y, ahead.x - ferry.x))
    }

    /// World offset of a model-texel point after turning the hull to `angle`.
    static func worldOffset(_ x: CGFloat, _ y: CGFloat, angle: Int) -> CGVector {
        let heading = CityVoxelStack.heading(angleStep: angle)
        let c = cos(heading), s = sin(heading)
        return CGVector(dx: (x * c - y * s) / texelsPerWorldUnit, dy: (x * s + y * c) / texelsPerWorldUnit)
    }

    /// World position of the bow lantern glass, floating at the water surface.
    static func ferryLanternPoint(_ ferry: CityVehicle) -> (x: CGFloat, y: CGFloat, z: CGFloat) {
        let socket = ferryLanternSocket
        let offset = worldOffset(CGFloat(socket.x), CGFloat(socket.y), angle: ferryAngle(ferry))
        return (ferry.x + offset.dx, ferry.y + offset.dy,
                     CityWaterline.surfaceZ + CGFloat(socket.z) / texelsPerWorldUnit)
    }

    /// The hull's four ground corners in world units (stern-port first, counter-clockwise).
    static func ferryFootprint(center: CGPoint, angle: Int) -> [CGPoint] {
        let size = CityScale.Watercraft.ferry
        let hx = CGFloat(size.lengthTexels) / 2 / scale, hy = CGFloat(size.widthTexels) / 2 / scale
        return [(-hx, -hy), (hx, -hy), (hx, hy), (-hx, hy)].map { x, y in
            let offset = worldOffset(x, y, angle: angle)
            return CGPoint(x: center.x + offset.dx, y: center.y + offset.dy)
        }
    }

    /// Depth box of the floating hull: the turned footprint's bounds from the
    /// waterline to the funnel top.
    static func ferryBox(center: CGPoint, angle: Int) -> CityWorldBox {
        let corners = ferryFootprint(center: center, angle: angle)
        let z0 = CityWaterline.surfaceZ
        return CityWorldBox(minX: corners.map(\.x).min() ?? center.x, maxX: corners.map(\.x).max() ?? center.x,
                            minY: corners.map(\.y).min() ?? center.y, maxY: corners.map(\.y).max() ?? center.y,
                            minZ: z0, maxZ: z0 + CityScale.Watercraft.ferry.height)
    }

    // MARK: Ferry

    /// Hull half beam per one-texel column: a rounded stern and a tapered bow.
    private static func ferryBeam(_ x: Int) -> Int {
        if x < -28 { return 8 + (x + 30) }
        if x < 18 { return 10 }
        return max(2, 10 - (x - 17) * (x - 17) / 16)
    }

    /// Paddle-steamer river ferry: boot-topped cream hull, planked deck,
    /// windowed saloon under a red roof, teal wheelhouse, funnel and a brass
    /// bow lantern. `lit` warms the windows and the lantern glass.
    static func ferry(lit: Bool) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let half = CityScale.Watercraft.ferry.lengthTexels / 4
        let bootTop: UInt32 = 0x7E3426, hull: UInt32 = 0xE6D8BA, sheer: UInt32 = 0x3B7C83
        let strake: UInt32 = 0x8A5A36, rail: UInt32 = 0xF3EBD8
        let decks: [UInt32] = [0xC99A63, 0xBA8A56]
        let sideGate = -5..<6
        var x = -half
        while x < half {
            // Group equal-beam columns, split at the gate and plank seams.
            let beam = ferryBeam(x)
            let gate = sideGate.contains(x)
            var run = 1
            while x + run < half, run < 3, ferryBeam(x + run) == beam, sideGate.contains(x + run) == gate { run += 1 }
            stack.box(x, -beam, 0, run, 2 * beam, 1, bootTop, material: .metal)
            stack.box(x, -beam, 1, run, 2 * beam, 3, hull, material: .wood)
            stack.box(x, -beam, 4, run, 2 * beam, 1, sheer, material: .wood)
            for side in [-beam, beam - 1] {
                stack.box(x, side, 5, run, 1, 1, gate ? decks[0] : strake, material: .wood)
                if !gate { stack.box(x, side, 6, run, 1, 1, rail, material: .wood) }
            }
            stack.box(x, 1 - beam, 5, run, 2 * beam - 2, 1, decks[((x + half) / 3) & 1], material: .wood)
            x += run
        }
        stack.box(-half, -7, 6, 1, 14, 1, rail, material: .wood)

        // Aft benches with two passengers taking the air.
        for y in [-8, 6] { stack.box(-27, y, 6, 7, 2, 2, 0x8A5C3B, material: .wood) }
        for (px, py, coat) in [(-24, -5, UInt32(0x6A8262)), (-21, 3, UInt32(0xB85E51))] {
            stack.box(px, py, 6, 2, 2, 5, coat)
            stack.box(px, py, 11, 2, 2, 2, skin)
            stack.box(px, py, 13, 2, 2, 1, hair)
        }

        // Saloon: pillared side walls with a window bay between each pair.
        let cream: UInt32 = 0xEFE3C8
        let pane = lit ? litGlass : glass, paneGlow: UInt8 = lit ? 220 : 0
        stack.box(-15, -6, 6, 24, 12, 8, cream)
        for wall in [-7, 6] {
            for bay in stride(from: -16, to: 8, by: 4) {
                stack.box(bay, wall, 6, 1, 1, 8, cream)
                stack.box(bay + 1, wall, 6, 3, 1, 3, cream)
                stack.box(bay + 1, wall, 9, 3, 1, 3, pane, material: .glass, emission: paneGlow)
                stack.box(bay + 1, wall, 12, 3, 1, 2, cream)
            }
            stack.box(8, wall, 6, 2, 1, 8, cream)
        }
        // Stern door and the forward bay windows.
        stack.box(-16, -6, 6, 1, 4, 8, cream)
        stack.box(-16, -2, 6, 1, 4, 6, 0x6B4A33, material: .wood)
        stack.box(-16, -2, 12, 1, 4, 2, cream)
        stack.box(-16, 2, 6, 1, 4, 8, cream)
        stack.box(9, -6, 6, 1, 12, 3, cream)
        stack.box(9, -6, 9, 1, 12, 3, pane, material: .glass, emission: paneGlow)
        stack.box(9, -6, 12, 1, 12, 2, cream)
        for y in [-8, 7] { stack.box(-13, y, 9, 2, 1, 2, 0xE8743B) }
        stack.box(-17, -8, 14, 28, 16, 1, 0xB04A3A, material: .slate)

        // Wheelhouse: brass corner posts, glazed on three sides.
        stack.box(2, -3, 15, 6, 6, 3, 0x2A3B40)
        for (cx, cy) in [(1, -4), (8, -4), (1, 3), (8, 3)] {
            stack.box(cx, cy, 15, 1, 1, 4, brass, material: .metal)
        }
        let wheelhouseTeal: UInt32 = 0x2F6B70
        for wall in [-4, 3] {
            stack.box(2, wall, 15, 6, 1, 1, wheelhouseTeal, material: .wood)
            stack.box(2, wall, 16, 6, 1, 2, pane, material: .glass, emission: paneGlow / 2)
            stack.box(2, wall, 18, 6, 1, 1, wheelhouseTeal, material: .wood)
        }
        stack.box(8, -3, 15, 1, 6, 1, wheelhouseTeal, material: .wood)
        stack.box(8, -3, 16, 1, 6, 2, pane, material: .glass, emission: paneGlow / 2)
        stack.box(8, -3, 18, 1, 6, 1, wheelhouseTeal, material: .wood)
        stack.box(0, -5, 19, 10, 10, 1, 0x2E5B54, material: .slate)

        // Funnel with a sooty band.
        stack.box(-11, -2, 15, 4, 4, 4, 0xC0503C, material: .metal)
        stack.box(-11, -2, 19, 4, 4, 1, ink, material: .metal)

        // Bow bollard, lantern post and glass.
        stack.box(14, -1, 6, 2, 2, 2, iron, material: .metal)
        stack.box(25, 0, 6, 1, 1, 4, brass, material: .metal)
        stack.box(24, -1, 10, 3, 3, 3, lit ? 0xFFC779 : 0xD8A35A, material: .glass, emission: lit ? 255 : 0)
        stack.box(24, -1, 13, 3, 3, 1, brass, material: .metal)

        // Stern ensign.
        stack.box(-29, 0, 7, 1, 1, 9, iron, material: .metal)
        stack.box(-29, 1, 13, 1, 4, 3, 0x2F6FA0)
        return stack
    }

    /// Waterline pivot, bow +X. Mallard plumage and silhouette stay visible
    /// even when the leg-sized details merge at province raster stride.
    static func duck(drake: Bool) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let brown: UInt32 = drake ? 0x736F67 : 0x8B694C
        let wing: UInt32 = drake ? 0xA6A299 : 0xBF9868
        let head: UInt32 = drake ? 0x286857 : 0xA78159
        stack.box(-8, -3, 0, 14, 6, 4, brown)
        stack.box(-6, -2, 4, 10, 4, 2, wing)
        stack.box(-11, -2, 2, 4, 4, 2, brown)
        stack.box(-11, -1, 4, 3, 2, 1, wing)
        for y in [-4, 3] {
            stack.box(-4, y, 2, 5, 1, 3, wing)
            stack.box(-4, y, 2, 3, 1, 1, drake ? 0x516B95 : 0x765238)
        }
        stack.box(3, -2, 4, 4, 4, 3, drake ? 0xE9DDC4 : brown)
        stack.box(4, -2, 7, 5, 4, 4, head)
        stack.box(5, -1, 11, 3, 2, 1, head)
        stack.box(9, -1, 7, 4, 2, 2, 0xE0AB53)
        stack.box(7, -2, 9, 1, 1, 1, ink)
        stack.box(7, 1, 9, 1, 1, 1, ink)
        return stack
    }

    // MARK: Rowboat

    private static func rowboatBeam(_ x: Int) -> Int {
        if x >= 6 { return max(1, 7 - (x - 5) * (x - 5) * 6 / 81) }
        if x < -8 { return 7 - (-8 - x + 1) / 3 }
        return 7
    }

    /// Open clinker dinghy: painted strakes, wooden gunwale, floorboards,
    /// three thwarts and brass oarlocks. The rower is a separate stack so the
    /// hull keeps its extent.
    static func rowboatHull() -> CityVoxelStack {
        var stack = CityVoxelStack()
        let half = CityScale.Watercraft.rowboat.lengthTexels / 4
        let keel: UInt32 = 0x4A3E36, paint: UInt32 = 0xE9E1CC, stripe: UInt32 = 0xC75B45
        let gunwale: UInt32 = 0x9C6A40, floor: UInt32 = 0x7D5235
        for x in -half..<half {
            let beam = rowboatBeam(x)
            stack.box(x, -beam, 0, 1, 2 * beam, 1, keel, material: .wood)
            for side in [-beam, beam - 1] {
                stack.box(x, side, 1, 1, 1, 2, paint, material: .wood)
                stack.box(x, side, 3, 1, 1, 1, stripe, material: .wood)
                stack.box(x, side, 4, 1, 1, 1, gunwale, material: .wood)
            }
            if beam > 1 { stack.box(x, 1 - beam, 1, 1, 2 * beam - 2, 1, floor, material: .wood) }
        }
        // Transom and stem close the shell.
        let transom = rowboatBeam(-half)
        stack.box(-half, 1 - transom, 2, 1, 2 * transom - 2, 2, paint, material: .wood)
        stack.box(-half, 1 - transom, 4, 1, 2 * transom - 2, 1, gunwale, material: .wood)
        for (tx, length) in [(-9, 2), (0, 2), (8, 2)] {
            let beam = rowboatBeam(tx)
            stack.box(tx, 1 - beam, 3, length, 2 * beam - 2, 1, CityVoxelProps.wood, material: .wood)
        }
        for side in [-7, 6] { stack.box(1, side, 5, 1, 1, 2, brass, material: .metal) }
        return stack
    }

    /// Oar sweep for one rowing frame: blade fore-aft offset (+1 = catch toward
    /// the bow) and blade height (0 = buried in the water).
    static func rowerStroke(frame: Int) -> (sweep: CGFloat, bladeZ: Int) {
        let f = ((frame % rowerFrameCount) + rowerFrameCount) % rowerFrameCount
        let sweep = cos(CGFloat.pi * CGFloat(f) / 4)
        let bladeZ = f == 0 || f == 4 ? 1 : f < 4 ? 0 : 3
        return (sweep, bladeZ)
    }

    /// Rower in a striped jersey and boater, facing the stern, with both
    /// oars at the given stroke frame.
    static func rower(frame: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let stroke = rowerStroke(frame: frame)
        let lean = -Int(stroke.sweep.rounded())
        let handleX = Int((-2 * stroke.sweep).rounded())
        let bladeX = Int((5 * stroke.sweep).rounded())
        let navy: UInt32 = 0x2F4A78, jersey: UInt32 = 0xEDE6D6
        for z in 5..<10 { stack.box(lean - 1, -2, z, 2, 4, 1, z.isMultiple(of: 2) ? jersey : navy) }
        stack.box(lean - 1, -1, 10, 2, 2, 1, skin)
        stack.box(lean - 1, -1, 11, 1, 2, 1, skin)
        stack.box(lean, -1, 11, 1, 2, 1, hair)
        stack.box(lean - 2, -2, 12, 4, 4, 1, 0xD9B65E)
        stack.box(lean - 1, -1, 13, 2, 2, 1, 0xB04A3A)
        stack.box(handleX, -2, 7, 1, 4, 1, skin)
        let oar: UInt32 = CityVoxelProps.woodEdge
        for sign in [-1, 1] {
            // Shaft from the hand grip through the oarlock to the blade root.
            for step in 0...11 {
                let t = CGFloat(step) / 11
                let x = Int((CGFloat(handleX) + CGFloat(bladeX - handleX) * t).rounded())
                let z = Int((7 + CGFloat(stroke.bladeZ + 1 - 7) * t).rounded())
                let y = sign > 0 ? 2 + step : -3 - step
                stack.box(x, y, z, 1, 1, 1, oar, material: .wood)
            }
            let bladeY = sign > 0 ? 14 : -18
            stack.box(bladeX - 1, bladeY, stroke.bladeZ, 3, 4, 1, CityVoxelProps.wood, material: .wood)
        }
        return stack
    }

    // MARK: Mooring lines

    /// Gangway plank and two hemp lines from the landing stage onto the
    /// moored ferry, in landing-stage model texels.
    static func moorings(deckEdge: (Int) -> Int, hullSide: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let plank: UInt32 = 0xA86F45
        let edge = deckEdge(Int(CityVoxelWaterfront.gangwayX))
        for y in edge..<hullSide {
            let z = -7 + (y - edge) * 3 / max(1, hullSide - edge)
            stack.box(0, y, z, 9, 1, 1, plank, material: .wood)
            for rail in [0, 8] where y > edge { stack.box(rail, y, z + 2, 1, 1, 1, hemp, material: .wood) }
        }
        for x in [-13, 14] {
            let start = deckEdge(x) - 3
            for y in start..<hullSide {
                let t = CGFloat(y - start) / CGFloat(max(1, hullSide - start))
                let sag = Int((4 * t * (1 - t) * 2).rounded())
                stack.box(x, y, -5 + Int((CGFloat(2) * t).rounded()) - sag, 1, 1, 1, hemp, material: .wood)
            }
        }
        return stack
    }
}

extension CityRenderer {
    /// Ferry entity and its cast shadow on the water. The bank lip and the
    /// near arch face of the bridge hide whatever floats behind them.
    func enqueueVoxelFerry(queue: inout CityLiveQueue, ferry: CityVehicle, bounds: CGRect, load: CGFloat, horn: Date?,
                           celebration: Double, celebrationElapsed: TimeInterval?,
                           date: Date, sample: CityPalette.Sample, lighting: CityLighting.Sample) {
        let angle = CityVoxelWatercraft.ferryAngle(ferry)
        let pos = ferry.worldPosition
        let box = CityVoxelWatercraft.ferryBox(center: pos, angle: angle)
        let origin = IsoProjection.project(pos.x, pos.y, CityWaterline.surfaceZ)
        let wakeCount = 3 + Int((load * 4).rounded())
        let underBridge = pos.x < CityBridge.faceX + CityScale.Watercraft.ferry.length / 2
        let visibleWater = waterlineVisibleRegion(height: box.maxZ)
        let caster = shadowPainter(lighting)
        queue.shadows.add { ctx in
            var water = ctx
            water.clip(to: visibleWater)
            if underBridge { water.clip(to: Self.bridgeHull, options: .inverse) }
            caster.drawVoxelFerry(context: &water, ferry: ferry, angle: angle, wakeCount: wakeCount, load: load,
                                  date: date, sample: sample)
        }
        let lantern = CityVoxelWatercraft.ferryLanternPoint(ferry)
        queue.enqueue(
            CitySceneEntity(
                id: ferry.id, layer: .world,
                anchor: CityWorldAnchor(x: pos.x, y: pos.y, z: CityWaterline.surfaceZ),
                sortKey: IsoProjection.sortKey(x: pos.x, y: pos.y),
                box: box, screenBounds: bounds, projectedVisualBounds: bounds,
                hitTarget: staticPaths.bridgeTop.contains(origin) ? nil : .ferry
            )
        ) { [self] ctx in
            var context = ctx
            context.clip(to: visibleWater)
            if underBridge { context.clip(to: Self.bridgeHull, options: .inverse) }
            drawVoxelFerry(context: &context, ferry: ferry, angle: angle, wakeCount: wakeCount, load: load,
                           date: date, sample: sample)
            // Clip the hull against the shore, not the rising whistle
            // puffs above its cabin. The bridge can still cover both.
            let lanternPoint = IsoProjection.project(lantern.x, lantern.y, lantern.z)
            if visibleWater.contains(lanternPoint) {
                var effects = ctx
                if underBridge { effects.clip(to: Self.bridgeHull, options: .inverse) }
                drawFerryFX(context: &effects, lantern: lanternPoint, horn: horn, celebration: celebration,
                            celebrationElapsed: celebrationElapsed, date: date, sample: sample)
            }
        }
    }

    /// The voxel ferry on the recessed water: wake or berth ripples, then the
    /// hull. Shadow passes stamp only the hull's cast shadow.
    func drawVoxelFerry(context: inout GraphicsContext, ferry: CityVehicle, angle: Int, wakeCount: Int,
                        load: CGFloat, date: Date, sample: CityPalette.Sample) {
        let surfaceZ = CityWaterline.surfaceZ
        let origin = IsoProjection.project(ferry.x, ferry.y, surfaceZ)
        let lit = sample.night > 0.25
        if shadowLighting == nil {
            drawVoxelFerryWater(context: &context, ferry: ferry, angle: angle, wakeCount: wakeCount, load: load,
                                date: date, sample: sample)
        }
        drawVoxel(context: &context, key: "vehicle.ferry.voxel.\(lit ? 1 : 0)", at: origin, angle: angle,
                  surfaceZ: surfaceZ, lightCenter: IsoProjection.project(ferry.x, ferry.y),
                  scale: CityVoxelWatercraft.scale) {
            CityVoxelWatercraft.ferry(lit: lit)
        }
    }

    /// Texel foam: a V of dashes off the stern while underway, short lapping
    /// strokes along both sides at the berth.
    private func drawVoxelFerryWater(context: inout GraphicsContext, ferry: CityVehicle, angle: Int, wakeCount: Int,
                                     load: CGFloat, date: Date, sample: CityPalette.Sample) {
        let surfaceZ = CityWaterline.surfaceZ
        let texel = IsoProjection.s * CityVoxelWatercraft.scale / CityScale.groundTexelsPerWorldUnit
        let foam = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.82), sample: sample, attenuation: 0.78)
        func dash(_ x: CGFloat, _ y: CGFloat, length: CGFloat, opacity: Double) {
            let offset = CityVoxelWatercraft.worldOffset(x, y, angle: angle)
            let p = IsoProjection.project(ferry.x + offset.dx, ferry.y + offset.dy, surfaceZ)
            let w = (length * texel).rounded(.up), h = max(1, texel.rounded())
            context.fill(Path(CGRect(x: (p.x - w / 2).rounded(), y: p.y.rounded(), width: w, height: h)),
                         with: .color(foam.opacity(opacity)))
        }
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        if ferry.isDocked {
            let lap = CGFloat(sin(time * 1.7))
            for x in stride(from: -24, through: 20, by: 11) {
                for side: CGFloat in [-1, 1] {
                    dash(CGFloat(x) + 3 * lap * side, side * 11.5, length: 6, opacity: 0.45 + 0.15 * Double(lap))
                }
            }
            return
        }
        let drift = CGFloat((time * 3).truncatingRemainder(dividingBy: 1))
        let arms = wakeCount * 2
        for step in 0..<arms {
            let along = (CGFloat(step) + drift) * (6 + 2 * load)
            let fade = 1 - Double(step) / Double(arms) * 0.8
            for side: CGFloat in [-1, 1] {
                dash(-31 - along, side * (9 + along * 0.42), length: 5 + CGFloat(step), opacity: 0.7 * fade)
            }
            if step < 3 { dash(-33 - along, 0, length: 4, opacity: 0.5 * fade) }
        }
    }

    /// The moored or rowing dinghy: hull, then rower and oars.
    func drawVoxelRowboat(context: inout GraphicsContext, at world: CGPoint, angle: Int, frame: Int) {
        let surfaceZ = CityWaterline.surfaceZ
        let origin = IsoProjection.project(world.x, world.y, surfaceZ)
        drawVoxel(context: &context, key: "vehicle.rowboat.voxel", at: origin, angle: angle, surfaceZ: surfaceZ,
                  scale: CityVoxelWatercraft.scale, build: CityVoxelWatercraft.rowboatHull)
        drawVoxel(context: &context, key: "vehicle.rowboat.rower.\(frame)", at: origin, angle: angle,
                  surfaceZ: surfaceZ, scale: CityVoxelWatercraft.scale) {
            CityVoxelWatercraft.rower(frame: frame)
        }
    }
}

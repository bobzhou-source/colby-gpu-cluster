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
    static let ferryDeckTexels = 6
    static let rowerFrameCount = 8
    private static let rowerSeatTexels = 4
    static let rowerFloorTexels = 2
    static var rowerSeatHeightTexels: Int { Int(scale) * (rowerSeatTexels - rowerFloorTexels) }
    private static let rowingHalfSpanTexels = 18

    private static let ink: UInt32 = 0x26262B
    private static let iron: UInt32 = 0x3A3A40
    private static let brass: UInt32 = 0xCBB477
    private static let hemp: UInt32 = 0xC9B48A
    private static let glass: UInt32 = 0x3E5F6E
    private static let litGlass: UInt32 = 0xFFC66E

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
        let ferry = CityScale.Watercraft.ferry
        return hullBox(center: center, angle: angle, halfLength: ferry.length / 2, halfBeam: ferry.width / 2,
                       height: ferry.height)
    }

    static func rowboatBox(center: CGPoint, angle: Int, rowerHeight: CGFloat, rowing: Bool) -> CityWorldBox {
        let hull = CityScale.Watercraft.rowboat
        let crewHeight = CGFloat(CityWatercraftCrew.rowing.z) / texelsPerWorldUnit + rowerHeight
        let halfBeam = rowing ? CGFloat(rowingHalfSpanTexels) / texelsPerWorldUnit : hull.width / 2
        return hullBox(center: center, angle: angle, halfLength: hull.length / 2,
                       halfBeam: halfBeam, height: max(hull.height, crewHeight))
    }

    private static func hullBox(center: CGPoint, angle: Int, halfLength: CGFloat, halfBeam: CGFloat,
                                height: CGFloat) -> CityWorldBox {
        let heading = CityVoxelStack.heading(angleStep: angle)
        let c = abs(cos(heading)), s = abs(sin(heading))
        let dx = c * halfLength + s * halfBeam, dy = s * halfLength + c * halfBeam
        let waterZ = CityWaterline.surfaceZ
        return CityWorldBox(minX: center.x - dx, maxX: center.x + dx,
                            minY: center.y - dy, maxY: center.y + dy,
                            minZ: waterZ, maxZ: waterZ + height)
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
        let deckZ = ferryDeckTexels
        let cabinRoof = deckZ + CityScale.humanHeightTexels / 2 + 1
        let wheelhouseRoof = CityScale.Watercraft.ferry.heightTexels / 2 - 1
        let cabinHeight = cabinRoof - deckZ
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
                if !gate {
                    if (x + half).isMultiple(of: 2) {
                        stack.box(x, side, deckZ, 1, 1, 5, strake, material: .wood)
                    }
                    stack.box(x, side, deckZ + 4, run, 1, 1, rail, material: .wood)
                }
            }
            stack.box(x, 1 - beam, deckZ - 1, run, 2 * beam - 2, 1, decks[((x + half) / 3) & 1], material: .wood)
            x += run
        }
        stack.box(-half, -7, deckZ + 4, 1, 14, 1, rail, material: .wood)
        for y in [-7, 6] { stack.box(-half, y, deckZ, 1, 1, 4, strake, material: .wood) }

        // Aft benches flank the standing spaces reserved for real passengers.
        for y in [-9, 7] { stack.box(-26, y, deckZ, 6, 2, 3, 0x8A5C3B, material: .wood) }

        // Saloon: pillared side walls with a window bay between each pair.
        let cream: UInt32 = 0xEFE3C8
        let pane = lit ? litGlass : glass, paneGlow: UInt8 = lit ? 220 : 0
        stack.box(-15, -6, deckZ, 24, 12, cabinHeight, cream)
        for wall in [-7, 6] {
            for bay in stride(from: -16, to: 8, by: 4) {
                stack.box(bay, wall, deckZ, 1, 1, cabinHeight, cream)
                stack.box(bay + 1, wall, deckZ, 3, 1, 5, cream)
                stack.box(bay + 1, wall, deckZ + 5, 3, 1, 5, pane, material: .glass, emission: paneGlow)
                stack.box(bay + 1, wall, deckZ + 10, 3, 1, cabinHeight - 10, cream)
            }
            stack.box(8, wall, deckZ, 2, 1, cabinHeight, cream)
        }
        // Stern door and the forward bay windows.
        stack.box(-16, -6, deckZ, 1, 4, cabinHeight, cream)
        stack.box(-16, -2, deckZ, 1, 4, cabinHeight - 1, 0x6B4A33, material: .wood)
        stack.box(-16, -2, cabinRoof - 1, 1, 4, 1, cream)
        stack.box(-16, 2, deckZ, 1, 4, cabinHeight, cream)
        stack.box(9, -6, deckZ, 1, 12, 5, cream)
        stack.box(9, -6, deckZ + 5, 1, 12, 5, pane, material: .glass, emission: paneGlow)
        stack.box(9, -6, deckZ + 10, 1, 12, cabinHeight - 10, cream)
        for y in [-8, 7] { stack.box(-13, y, deckZ + 5, 2, 1, 2, 0xE8743B) }
        stack.box(-17, -8, cabinRoof, 28, 16, 1, 0xB04A3A, material: .slate)

        // Raised wheelhouse with brass corner posts and a wraparound windscreen.
        let wheelhouseZ = cabinRoof + 1
        let wheelhouseTeal: UInt32 = 0x2F6B70
        stack.box(-2, -4, wheelhouseZ, 11, 8, 4, wheelhouseTeal, material: .wood)
        for y in [-4, 3] {
            stack.box(-1, y, wheelhouseZ + 4, 9, 1, 4, pane, material: .glass, emission: paneGlow / 2)
            for x in [-2, 8] {
                stack.box(x, y, wheelhouseZ + 4, 1, 1, wheelhouseRoof - wheelhouseZ - 4, brass, material: .metal)
            }
        }
        stack.box(-2, -3, wheelhouseZ + 4, 1, 6, 4, pane, material: .glass, emission: paneGlow / 2)
        stack.box(8, -3, wheelhouseZ + 4, 1, 6, 4, pane, material: .glass, emission: paneGlow / 2)
        stack.box(-3, -5, wheelhouseRoof - 1, 13, 10, 1, wheelhouseTeal, material: .wood)
        stack.box(-3, -5, wheelhouseRoof, 13, 10, 1, 0x2E5B54, material: .slate)

        // Funnel with a sooty band.
        stack.box(-11, -2, wheelhouseZ, 4, 4, wheelhouseRoof - wheelhouseZ, 0xC0503C, material: .metal)
        stack.box(-11, -2, wheelhouseRoof, 4, 4, 1, ink, material: .metal)

        // Bow bollard, lantern post and glass.
        stack.box(14, -1, deckZ, 2, 2, 2, iron, material: .metal)
        stack.box(25, 0, deckZ, 1, 1, 4, brass, material: .metal)
        stack.box(24, -1, 10, 3, 3, 3, lit ? 0xFFC779 : 0xD8A35A, material: .glass, emission: lit ? 255 : 0)
        stack.box(24, -1, 13, 3, 3, 1, brass, material: .metal)

        // Stern ensign.
        stack.box(-29, 0, deckZ, 1, 1, 14, iron, material: .metal)
        stack.box(-29, 1, deckZ + 11, 1, 4, 3, 0x2F6FA0)
        return stack
    }

    static func boardedFerry(lit: Bool, port: CityVoxelActors?, starboard: CityVoxelActors?) -> CityVoxelStack {
        var hull = ferry(lit: lit)
        hull.magnify(by: Float(scale))
        port?.addAboard(CityWatercraftCrew.port, to: &hull)
        starboard?.addAboard(CityWatercraftCrew.starboard, to: &hull)
        return hull
    }

    /// Waterline pivot, bow +X. Mallard plumage and silhouette stay visible
    /// even when the leg-sized details merge at province raster stride.
    static func duck(drake: Bool) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let brown: UInt32 = drake ? 0x736F67 : 0x8B694C
        let wing: UInt32 = drake ? 0xA6A299 : 0xBF9868
        let head: UInt32 = drake ? 0x286857 : 0xA78159
        stack.box(-4, -2, 0, 7, 4, 2, brown)
        stack.box(-5, -1, 1, 2, 2, 1, wing)
        stack.box(-3, -2, 2, 4, 4, 1, wing)
        for y in [-2, 1] {
            stack.box(-3, y, 1, 2, 1, 1, drake ? 0x516B95 : 0x765238)
        }
        stack.box(1, -1, 2, 2, 2, 1, drake ? 0xE9DDC4 : brown)
        stack.box(2, -1, 3, 2, 2, 2, head)
        stack.box(3, -1, 4, 1, 1, 1, ink)
        stack.box(4, -1, 3, 1, 2, 1, 0xE0AB53)
        return stack
    }

    // MARK: Rowboat

    private static func rowboatBeam(_ x: Int) -> Int {
        if x >= 6 { return max(1, 7 - (x - 5) * (x - 5) * 6 / 81) }
        if x < -8 { return 7 - (-8 - x + 1) / 3 }
        return 7
    }

    /// Open clinker dinghy: painted strakes, wooden gunwale, floorboards,
    /// three thwarts and brass oarlocks.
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
            if beam > 1 { stack.box(x, 1 - beam, 1, 1, 2 * beam - 2, rowerFloorTexels - 1, floor, material: .wood) }
        }
        // Transom and stem close the shell.
        let transom = rowboatBeam(-half)
        stack.box(-half, 1 - transom, 2, 1, 2 * transom - 2, 2, paint, material: .wood)
        stack.box(-half, 1 - transom, 4, 1, 2 * transom - 2, 1, gunwale, material: .wood)
        for (tx, length) in [(-9, 2), (-1, 2), (8, 2)] {
            let beam = rowboatBeam(tx)
            stack.box(tx, 1 - beam, rowerSeatTexels - 1, length, 2 * beam - 2, 1, CityVoxelProps.wood, material: .wood)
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

    /// The actor faces astern, so the world-model oar grip points opposite
    /// local X and is converted from two-texel pitch to the native ruler.
    static func rowerGripX(frame: Int) -> Int {
        -2 * oarHandleX(sweep: rowerStroke(frame: frame).sweep)
    }

    private static func oarHandleX(sweep: CGFloat) -> Int { Int((-2 * sweep).rounded()) }

    /// One native stamp resolves the shared actor, gunwales and oars
    /// without overpainting either the open hull or the rower's legs.
    static func rowboat(frame: Int?, rower: CityVoxelActors? = nil) -> CityVoxelStack {
        var hull = rowboatHull()
        if let frame {
            addOars(to: &hull, frame: frame)
        } else {
            // Oars laid inboard when the rower ducks below the gunwale.
            for y in [-5, 4] {
                hull.box(-10, y, rowerSeatTexels, 16, 1, 1, CityVoxelProps.woodEdge, material: .wood)
                hull.box(5, y - 1, rowerSeatTexels, 4, 2, 1, CityVoxelProps.wood, material: .wood)
            }
        }
        hull.magnify(by: Float(scale))
        rower?.addAboard(CityWatercraftCrew.rowing, to: &hull)
        return hull
    }

    private static func addOars(to stack: inout CityVoxelStack, frame: Int) {
        let stroke = rowerStroke(frame: frame)
        let handleX = oarHandleX(sweep: stroke.sweep)
        let bladeX = Int((5 * stroke.sweep).rounded())
        let gripZ = rowerSeatTexels + 3
        let oar: UInt32 = CityVoxelProps.woodEdge
        for sign in [-1, 1] {
            // Each shaft pivots at its oarlock, not at the gunwale's edge.
            for step in 0...11 {
                let t = step < 5 ? CGFloat(step) / 4 : CGFloat(step - 4) / 7
                let (fromX, fromZ, toX, toZ) = step < 5
                    ? (handleX, gripZ, 1, 6) : (1, 6, bladeX, stroke.bladeZ + 1)
                let x = fromX + Int((CGFloat(toX - fromX) * t).rounded())
                let z = fromZ + Int((CGFloat(toZ - fromZ) * t).rounded())
                let y = sign > 0 ? 2 + step : -3 - step
                stack.box(x, y, z, 1, 1, 1, oar, material: .wood)
            }
            let bladeY = sign > 0 ? rowingHalfSpanTexels - 4 : -rowingHalfSpanTexels
            stack.box(bladeX - 1, bladeY, stroke.bladeZ, 3, 4, 1, CityVoxelProps.wood, material: .wood)
        }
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
    func enqueueVoxelFerry(queue: inout CityLiveQueue, ferry: CityVehicle, crew: CityWatercraftCrew,
                           bounds: CGRect, load: CGFloat, horn: Date?,
                           celebration: Double, celebrationElapsed: TimeInterval?,
                           date: Date, sample: CityPalette.Sample, lighting: CityLighting.Sample) {
        guard let voxelFrame else { return }
        let port = crew.portPassenger.map { CityVoxelActors(agent: $0, field: voxelFrame, reduceMotion: reduceMotion) }
        let starboard = crew.starboardPassenger.map { CityVoxelActors(agent: $0, field: voxelFrame, reduceMotion: reduceMotion) }
        let angle = CityVoxelWatercraft.ferryAngle(ferry)
        let pos = ferry.worldPosition
        let box = CityVoxelWatercraft.ferryBox(center: pos, angle: angle)
        let origin = IsoProjection.project(pos.x, pos.y, CityWaterline.surfaceZ)
        let wakeCount = 3 + Int((load * 4).rounded())
        let underBridge = pos.x < CityBridge.faceX + CityScale.Watercraft.ferry.length / 2
        let visibleWater = waterlineVisibleRegion(height: box.maxZ)
        let opening = staticPaths.river
        let surface = opening.offsetBy(dx: 0, dy: CityWaterline.screenDrop)
        let caster = shadowPainter(lighting)
        queue.shadows.add { ctx in
            var water = ctx
            water.clip(to: opening)
            water.clip(to: surface)
            if underBridge { water.clip(to: CityBridgeArtwork.hull, options: .inverse) }
            caster.drawVoxelFerry(context: &water, ferry: ferry, angle: angle, wakeCount: wakeCount, load: load,
                                  port: port, starboard: starboard, date: date, sample: sample)
        }
        let lantern = CityVoxelWatercraft.ferryLanternPoint(ferry)
        queue.enqueue(
            CitySceneEntity(
                id: ferry.id, layer: .world,
                anchor: CityWorldAnchor(x: pos.x, y: pos.y, z: CityWaterline.surfaceZ),
                sortKey: IsoProjection.sortKey(x: pos.x, y: pos.y),
                box: box, screenBounds: bounds, projectedVisualBounds: bounds,
                hitTarget: underBridge && CityBridgeArtwork.hull.contains(origin) ? nil : .ferry
            )
        ) { [self] ctx in
            var context = ctx
            context.clip(to: visibleWater)
            if underBridge { context.clip(to: CityBridgeArtwork.hull, options: .inverse) }
            drawVoxelFerry(context: &context, ferry: ferry, angle: angle, wakeCount: wakeCount, load: load,
                           port: port, starboard: starboard, date: date, sample: sample)
            // Clip the hull against the shore, not the rising whistle
            // puffs above its cabin. The bridge can still cover both.
            let lanternPoint = IsoProjection.project(lantern.x, lantern.y, lantern.z)
            if visibleWater.contains(lanternPoint) {
                var effects = ctx
                if underBridge { effects.clip(to: CityBridgeArtwork.hull, options: .inverse) }
                drawFerryFX(context: &effects, lantern: lanternPoint, horn: horn, celebration: celebration,
                            celebrationElapsed: celebrationElapsed, date: date, sample: sample)
            }
        }
    }

    /// The voxel ferry on the recessed water: wake or berth ripples, then the
    /// hull. Shadow passes stamp only the hull's cast shadow.
    private func drawVoxelFerry(context: inout GraphicsContext, ferry: CityVehicle, angle: Int, wakeCount: Int,
                                load: CGFloat, port: CityVoxelActors?, starboard: CityVoxelActors?,
                                date: Date, sample: CityPalette.Sample) {
        let surfaceZ = CityWaterline.surfaceZ
        let origin = IsoProjection.project(ferry.x, ferry.y, surfaceZ)
        let lit = sample.night > 0.25
        if shadowLighting == nil {
            drawVoxelFerryWater(context: &context, ferry: ferry, angle: angle, wakeCount: wakeCount, load: load,
                                date: date, sample: sample)
        }
        let key = "vehicle.ferry.voxel.\(lit ? 1 : 0).\(port?.key ?? "-").\(starboard?.key ?? "-")"
        drawVoxel(context: &context, key: key, at: origin, angle: angle,
                  surfaceZ: surfaceZ, lightCenter: IsoProjection.project(ferry.x, ferry.y)) {
            CityVoxelWatercraft.boardedFerry(lit: lit, port: port, starboard: starboard)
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

    /// The hull, rower, and oars share one box in the world depth queue.
    func enqueueVoxelRowboat(queue: inout CityLiveQueue, pose: CityWatercraftCrew.RowboatPose, rower: CityAgentFrame,
                             visibleRect: CGRect, lighting: CityLighting.Sample) {
        guard let voxelFrame else { return }
        let world = pose.position
        let surfaceZ = CityWaterline.surfaceZ
        let rowing = rower.state == .sit
        let frame = rowing ? pose.frame : nil
        let grip = frame.map(CityVoxelWatercraft.rowerGripX(frame:))
        let actor = CityVoxelActors(agent: rower, field: voxelFrame, reduceMotion: reduceMotion, oarGripX: grip)
        let box = CityVoxelWatercraft.rowboatBox(center: world, angle: pose.angle, rowerHeight: actor.height, rowing: rowing)
        let bounds = box.projectedBounds.insetBy(dx: -2, dy: -2)
        guard visibleRect.intersects(bounds) else { return }
        let opening = staticPaths.river
        let surface = opening.offsetBy(dx: 0, dy: CityWaterline.screenDrop)
        let visibleWater = waterlineVisibleRegion(height: box.maxZ)
        let caster = shadowPainter(lighting)
        queue.shadows.add { ctx in
            var water = ctx
            water.clip(to: opening)
            water.clip(to: surface)
            caster.drawVoxelRowboat(context: &water, pose: pose, actor: actor, frame: frame)
        }
        queue.enqueue(CitySceneEntity(
            id: "river-rowboat", layer: .world, anchor: .init(x: world.x, y: world.y, z: surfaceZ),
            sortKey: box.centroidKey, box: box, screenBounds: bounds, projectedVisualBounds: bounds
        )) { [self] ctx in
            var water = ctx
            water.clip(to: visibleWater)
            drawVoxelRowboat(context: &water, pose: pose, actor: actor, frame: frame)
        }
    }

    private func drawVoxelRowboat(context: inout GraphicsContext, pose: CityWatercraftCrew.RowboatPose,
                                  actor: CityVoxelActors, frame: Int?) {
        let surfaceZ = CityWaterline.surfaceZ
        let origin = IsoProjection.project(pose.position.x, pose.position.y, surfaceZ)
        let key = "vehicle.rowboat.voxel.\(frame ?? -1).\(actor.key)"
        drawVoxel(context: &context, key: key, at: origin, angle: pose.angle, surfaceZ: surfaceZ) {
            CityVoxelWatercraft.rowboat(frame: frame, rower: actor)
        }
    }
}

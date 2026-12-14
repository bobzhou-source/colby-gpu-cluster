import CoreGraphics
import Foundation
import SwiftUI

/// The ferry landing on the east bank: a paved stone quay whose steps follow
/// the shore bevel down to a timber landing stage on piles, a ticket booth,
/// cargo, bollards and a brass lantern. Authored at half scale, stamped at
/// scale 2 in the berth frame: +X runs downstream along the bank, +Y points
/// out over the water toward the moored ferry.
enum CityVoxelWaterfront {
    static let angle = 7
    static let scale: CGFloat = 2
    static var texelsPerWorldUnit: CGFloat { CityScale.groundTexelsPerWorldUnit / scale }

    static let axisX: CGVector = {
        let heading = CityVoxelStack.heading(angleStep: angle)
        return CGVector(dx: cos(heading), dy: sin(heading))
    }()
    static var axisY: CGVector { CGVector(dx: -axisX.dy, dy: axisX.dx) }

    /// Bank point straight landward of the mooring: the stamp pivot.
    static let pivot: CGPoint = {
        let mooring = CityVehicleSystem.ferryDock.mooring
        var near: CGFloat = 0, far: CGFloat = 6
        for _ in 0..<48 {
            let mid = (near + far) / 2
            let p = CGPoint(x: mooring.x - axisY.dx * mid, y: mooring.y - axisY.dy * mid)
            if p.x > eastBankX(atWorldY: p.y) { far = mid } else { near = mid }
        }
        return CGPoint(x: mooring.x - axisY.dx * near, y: mooring.y - axisY.dy * near)
    }()

    /// Model-texel Y of the moored hull's landward side.
    static var hullSideY: Int {
        let mooring = CityVehicleSystem.ferryDock.mooring
        let standoff = (mooring.x - pivot.x) * axisY.dx + (mooring.y - pivot.y) * axisY.dy
        let halfBeam = CGFloat(CityScale.Watercraft.ferry.widthTexels) / 2 / scale
        return Int((standoff * texelsPerWorldUnit - halfBeam).rounded(.down))
    }

    /// Quay extent along the bank and landward, in model texels.
    static let quayX = -46..<30
    static let quayLandY = -16
    /// Timber landing stage spans: outer edge Y per downstream run. The edge
    /// steps in as the ferry's departure line swings toward the bank.
    static let deckSpans: [(x: Range<Int>, edge: Int)] = [
        (-46 ..< -27, 25), (-27..<0, 23), (0..<9, 21), (9..<18, 20), (18..<26, 19),
    ]
    static var deckX: Range<Int> { deckSpans[0].x.lowerBound..<deckSpans[deckSpans.count - 1].x.upperBound }
    static let pileXs = [-42, -33, -24, -15, -6, 3, 12, 21]
    static let lanternBase = SIMD2<Int>(-31, 20)
    static let lanternGlassZ = 6, lanternGlassHeight = 4
    static let boothOrigin = SIMD2<Int>(-45, -15)
    static let boothHeight = 17
    private static let benchX = -20
    private static let benchY = -12
    private static let benchWidth = 8

    enum Stop: CaseIterable, Hashable, Sendable {
        case entrance, ticketBooth, bench, pier, waiting
    }

    struct WalkPoint: Sendable {
        let point: CGPoint
        let z: CGFloat
        let stop: Stop?
    }

    /// Walk the actual gravel, stone treads and timber deck, around the
    /// furniture and bollards. Both the mesh and the nav graph share the
    /// berth frame and the height of each surface.
    static let walkingPaths: [[WalkPoint]] = {
        func at(_ x: CGFloat, _ y: CGFloat, _ stop: Stop? = nil, seat: Bool = false) -> WalkPoint {
            let point = world(x, y)
            return WalkPoint(point: point, z: seat ? 2 / texelsPerWorldUnit : walkingSurface(at: point) ?? 0, stop: stop)
        }
        let stairX = gangwayX
        let pierY = CGFloat(deckEdge(atX: Int(stairX))) - 1
        let entrance = at(-4, CGFloat(quayLandY - 13), .entrance)
        let junction = at(-4, -18)
        let head = at(stairX, -7)
        let pier = at(stairX, pierY, .pier)
        let stairs = stride(from: -5, to: Int(pierY), by: 2).map { at(stairX, CGFloat($0)) }
        let seatX = CGFloat(benchX + benchWidth / 2)
        return [
            [entrance, junction, head] + stairs + [pier, at(-3, pierY, .waiting)],
            [junction, at(seatX, CGFloat(benchY + 3)), at(seatX, CGFloat(benchY) + 1.2, .bench, seat: true)],
            [junction, at(-18, -23), at(-40, -23, .ticketBooth)],
        ]
    }()

    private static let deckTop = -7

    private static func deckStart(atX x: Int) -> Int { toeY(atX: x) - 4 }

    private static func treadTop(x: Int, y: Int) -> Int? {
        let fraction = bevelFraction(at: world(CGFloat(x) + 1, CGFloat(y) + 1))
        guard fraction < 1 else { return nil }
        if fraction == 0 { return y == quayLandY || x == quayX.lowerBound ? 2 : 1 }
        if x == quayX.lowerBound { return 2 }
        return 1 - 2 * Int((fraction * 5).rounded(.up))
    }

    static func walkingSurface(at point: CGPoint) -> CGFloat? {
        let dx = point.x - pivot.x, dy = point.y - pivot.y
        let x = (dx * axisX.dx + dy * axisX.dy) * texelsPerWorldUnit
        let y = (dx * axisY.dx + dy * axisY.dy) * texelsPerWorldUnit
        guard CGFloat(quayX.lowerBound) <= x, x < CGFloat(quayX.upperBound),
              CGFloat(quayLandY - 14) <= y, y < CGFloat(deckSpans[0].edge) else { return nil }
        if y < CGFloat(quayLandY) {
            return x >= -8 && x < 2 ? 1 / texelsPerWorldUnit : nil
        }
        let row = Int(floor(y / 2)) * 2, col = Int(floor(x / 2)) * 2
        if deckX.contains(col), row >= deckStart(atX: col) {
            return y < CGFloat(deckEdge(atX: col)) ? CGFloat(deckTop) / texelsPerWorldUnit : nil
        }
        return treadTop(x: col, y: row).map { CGFloat($0) / texelsPerWorldUnit }
    }

    /// The transient connection from the ferry's side gate to the pier.
    /// It only exists while the ferry is moored, not in the static graph.
    static let gangwayX: CGFloat = 4.5
    static let boardingPoint = world(gangwayX, CGFloat(hullSideY) + 1.5)
    static var boardingZ: CGFloat {
        CityWaterline.surfaceZ + CGFloat(CityVoxelWatercraft.ferryDeckTexels) / CityVoxelWatercraft.texelsPerWorldUnit
    }

    static func deckEdge(atX x: Int) -> Int {
        deckSpans.first { $0.x.contains(x) }?.edge ?? deckSpans[deckSpans.count - 1].edge
    }

    static func world(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let t = texelsPerWorldUnit
        return CGPoint(x: pivot.x + (axisX.dx * x + axisY.dx * y) / t, y: pivot.y + (axisX.dy * x + axisY.dy * y) / t)
    }

    static func eastBankX(atWorldY y: CGFloat) -> CGFloat {
        let s = (y - 28) / 112
        return CityScape.riverCenter(s).x + CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)
    }

    /// 0 on the lawn, rising to 1 at the bevel toe and over open water.
    static func bevelFraction(at p: CGPoint) -> CGFloat {
        min(1, max(0, (eastBankX(atWorldY: p.y) - p.x) / CityShoreline.bevelRun))
    }

    /// First texel row, per two-texel column, where the bevel meets the water.
    static func toeY(atX x: Int) -> Int {
        var y = quayLandY
        while y < 40, bevelFraction(at: world(CGFloat(x) + 1, CGFloat(y) + 1)) < 1 { y += 1 }
        return y
    }

    /// World corners of a model-texel rectangle in the berth frame.
    static func corners(x: Range<Int>, y: Range<Int>) -> [CGPoint] {
        let x0 = CGFloat(x.lowerBound), x1 = CGFloat(x.upperBound)
        let y0 = CGFloat(y.lowerBound), y1 = CGFloat(y.upperBound)
        return [world(x0, y0), world(x1, y0), world(x1, y1), world(x0, y1)]
    }

    /// Landing stage footprints (one convex quad per span), for clearance checks.
    static var deckFootprints: [[CGPoint]] {
        deckSpans.map { corners(x: $0.x, y: quayLandY..<$0.edge) }
    }

    static func box(around points: [CGPoint], z0: CGFloat, z1: CGFloat) -> CityWorldBox {
        CityWorldBox(minX: points.map(\.x).min() ?? 0, maxX: points.map(\.x).max() ?? 0,
                     minY: points.map(\.y).min() ?? 0, maxY: points.map(\.y).max() ?? 0, minZ: z0, maxZ: z1)
    }

    static let quayBox = box(around: corners(x: quayX, y: (quayLandY - 14)..<hullSideY),
                            z0: CityWaterline.surfaceZ, z1: 11 / texelsPerWorldUnit)
    static let boothBox = box(around: corners(x: (boothOrigin.x - 1)..<(boothOrigin.x + 11),
                                             y: (boothOrigin.y - 3)..<(boothOrigin.y + 11)),
                             z0: 0, z1: CGFloat(boothHeight) / texelsPerWorldUnit)
    static let lanternBox = box(around: corners(x: (lanternBase.x - 1)..<(lanternBase.x + 3),
                                                y: (lanternBase.y - 1)..<(lanternBase.y + 3)),
                                z0: -7 / texelsPerWorldUnit,
                                z1: CGFloat(lanternGlassZ + lanternGlassHeight + 2) / texelsPerWorldUnit)
    static let projectedBounds = quayBox.projectedBounds.union(boothBox.projectedBounds)
        .union(lanternBox.projectedBounds).insetBy(dx: -2, dy: -2)

    static var lanternPoint: (x: CGFloat, y: CGFloat, z: CGFloat) {
        let p = world(CGFloat(lanternBase.x) + 1, CGFloat(lanternBase.y) + 1)
        return (p.x, p.y, (CGFloat(lanternGlassZ) + CGFloat(lanternGlassHeight) / 2) / texelsPerWorldUnit)
    }

    static let lanternLightColor: UInt32 = 0xFFC779
    static let lanternLightRadius: CGFloat = 3.6
    static let lanternLightPower: CGFloat = 1.3

    /// The lantern as a model-texel light about the pivot, for the port stamps.
    static let lanternLights: [CityPixelLight] = {
        let p = lanternPoint, t = Float(texelsPerWorldUnit)
        return [CityPixelLight(position: SIMD3(Float(p.x - pivot.x), Float(p.y - pivot.y), Float(p.z)) * t,
                               color: lanternLightColor, radius: Float(lanternLightRadius) * t,
                               intensity: Float(lanternLightPower))]
    }()

    // MARK: Stacks

    private static let ashlar: [UInt32] = [0xA79A86, 0x9E927F, 0xB2A691, 0x948877]
    private static let paving: [UInt32] = [0xB9AC95, 0xAA9D87]
    private static let coping: UInt32 = 0xD2C6AF
    private static let wetStone: UInt32 = 0x7F8574
    private static let algae: UInt32 = 0x5C6656
    private static let planks: [UInt32] = [0xB47B4D, 0xA86F45]
    private static let pileWood: UInt32 = 0x6E4A2F
    private static let iron: UInt32 = 0x3A3A40

    /// Paved quay, bevel steps and the landing stage on its piles. Steps drop
    /// two texels per tread toward the water; every riser faces away from
    /// the camera, so the treads read as a flight of stone stairs.
    static func quay() -> CityVoxelStack {
        var stack = CityVoxelStack()
        for x in stride(from: quayX.lowerBound, to: quayX.upperBound, by: 2) {
            let end = deckX.contains(x) ? deckStart(atX: x) : Int.max
            var y = quayLandY
            while y < end, let top = treadTop(x: x, y: y) {
                let cell = (x / 2 + y / 2) & 3
                if top >= 1 {
                    let curb = top == 2
                    let base = x == quayX.lowerBound ? -11 : 0
                    stack.box(x, y, base, 2, 2, top - base, curb ? coping : paving[((x >> 2) + (y >> 2)) & 1],
                              material: .stone)
                } else {
                    let color = top <= -9 ? algae : top == -7 ? wetStone : ashlar[cell]
                    stack.box(x, y, -11, 2, 2, top + 11, color, material: .stone)
                }
                y += 2
            }
        }
        // Gravel path from the lawn to the head of the stairs.
        for y in stride(from: quayLandY - 14, to: quayLandY, by: 2) {
            for x in stride(from: -8, to: 2, by: 2) {
                stack.box(x, y, 0, 2, 2, 1, (x / 2 + y / 2) & 1 == 0 ? 0xBFAE8C : 0xAE9C7B, material: .stone)
            }
        }
        // Landing stage: planks across two-texel stringers, an edge beam, piles.
        for span in deckSpans {
            for x in stride(from: span.x.lowerBound, to: span.x.upperBound, by: 2) {
                let inner = deckStart(atX: x)
                stack.box(x, inner, deckTop - 1, 2, span.edge - inner - 1, 1, planks[(x / 2) & 1], material: .wood)
                stack.box(x, span.edge - 1, -9, 2, 1, 2, CityVoxelProps.endGrain, material: .wood)
            }
        }
        let first = deckSpans[0].x.lowerBound
        for y in stride(from: toeY(atX: first) - 2, to: deckSpans[0].edge - 1, by: 4) {
            stack.box(first, y, -10, 2, 2, 2, pileWood, material: .wood)
        }
        for x in pileXs {
            let edge = deckEdge(atX: x)
            stack.box(x, edge - 2, -10, 2, 2, 7, pileWood, material: .wood)
            stack.box(x, edge - 2, -3, 2, 2, 1, 0x4A3326, material: .wood)
        }
        // Cast-iron bollards and a coil of hemp on the stage.
        for x in [-13, 14] {
            let edge = deckEdge(atX: x)
            stack.box(x, edge - 4, -7, 2, 2, 2, iron, material: .metal)
            stack.box(x, edge - 4, -5, 2, 2, 1, 0x4A4A52, material: .metal)
        }
        let coilY = deckEdge(atX: -6) - 6
        for (cx, cy, w, d) in [(-7, coilY, 3, 1), (-7, coilY + 2, 3, 1), (-7, coilY + 1, 1, 1), (-5, coilY + 1, 1, 1)] {
            stack.box(cx, cy, -7, w, d, 1, 0xC9B48A, material: .wood)
        }
        // Cargo by the stair head: banded crates and a barrel.
        for (cx, cy, cz) in [(8, -14, 1), (13, -13, 1), (10, -13, 6)] {
            stack.box(cx, cy, cz, 5, 5, 2, CityVoxelProps.wood, material: .wood)
            stack.box(cx, cy, cz + 2, 5, 5, 1, 0x8A5C3B, material: .wood)
            stack.box(cx, cy, cz + 3, 5, 5, 2, CityVoxelProps.woodEdge, material: .wood)
        }
        for (z, h, color) in [(1, 1, UInt32(0x5E4330)), (2, 2, UInt32(0x8A5C3B)), (4, 1, UInt32(0x5E4330)),
                              (5, 1, UInt32(0xA2724A))] {
            stack.box(19, -12, z, 3, 3, h, color, material: .wood)
        }
        // A bench facing the river and a lifebuoy stand at the stair head.
        for legX in [benchX, benchX + benchWidth - 1] { stack.box(legX, benchY, 1, 1, 2, 1, iron, material: .metal) }
        stack.box(benchX, benchY, 2, benchWidth, 2, 1, CityVoxelProps.woodEdge, material: .wood)
        stack.box(benchX, benchY - 1, 2, benchWidth, 1, 3, CityVoxelProps.wood, material: .wood)
        stack.box(-2, -4, 1, 1, 1, 8, 0xEFE3C8, material: .wood)
        let buoy: UInt32 = 0xE8743B, band: UInt32 = 0xF3EBD8
        stack.box(-3, -5, 7, 3, 1, 1, band)
        stack.box(-3, -5, 3, 3, 1, 1, band)
        stack.box(-4, -5, 4, 1, 1, 3, buoy)
        stack.box(0, -5, 4, 1, 1, 3, buoy)
        return stack
    }

    /// Iron lantern post on the stage's upstream corner, glass lit by `emission`.
    static func lantern(emission: UInt8) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let x = lanternBase.x, y = lanternBase.y, glass = lanternGlassZ
        stack.box(x - 1, y - 1, -7, 4, 4, 1, iron, material: .metal)
        stack.box(x, y, -6, 2, 2, glass - 1 + 6, iron, material: .metal)
        stack.box(x - 1, y - 1, glass - 1, 4, 4, 1, CityVoxelProps.brass, material: .metal)
        // Iron corner frame around a cross of glass panes.
        let h = lanternGlassHeight, pane: UInt32 = emission > 0 ? lanternLightColor : 0x5E6B6A
        for (cx, cy) in [(x - 1, y - 1), (x + 2, y - 1), (x - 1, y + 2), (x + 2, y + 2)] {
            stack.box(cx, cy, glass, 1, 1, h, iron, material: .metal)
        }
        stack.box(x, y - 1, glass, 2, 4, h, pane, material: .glass, emission: emission)
        stack.box(x - 1, y, glass, 4, 2, h, pane, material: .glass, emission: emission)
        stack.box(x - 1, y - 1, glass + h, 4, 4, 1, iron, material: .slate)
        stack.box(x, y, glass + lanternGlassHeight + 1, 2, 2, 1, CityVoxelProps.brass, material: .metal)
        return stack
    }

    /// Teal ticket booth with a striped awning over the land-side window.
    static func booth(lit: Bool) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let x0 = boothOrigin.x, y0 = boothOrigin.y
        let teal: UInt32 = 0x3B7C83, cream: UInt32 = 0xEFE3C8
        let pane: UInt32 = lit ? 0xFFC66E : 0x3E5F6E, glow: UInt8 = lit ? 210 : 0
        stack.box(x0 - 1, y0 - 1, 0, 12, 12, 2, 0x9E927F, material: .stone)
        for (px, py) in [(x0, y0), (x0 + 9, y0), (x0, y0 + 9), (x0 + 9, y0 + 9)] {
            stack.box(px, py, 2, 1, 1, 9, cream, material: .wood)
        }
        // Window wall facing the path, with a counter.
        stack.box(x0 + 1, y0, 2, 2, 1, 9, teal, material: .wood)
        stack.box(x0 + 3, y0, 2, 4, 1, 4, cream, material: .wood)
        stack.box(x0 + 3, y0, 6, 4, 1, 4, pane, material: .glass, emission: glow)
        stack.box(x0 + 3, y0, 10, 4, 1, 1, teal, material: .wood)
        stack.box(x0 + 7, y0, 2, 2, 1, 9, teal, material: .wood)
        // Upstream wall with a porthole.
        stack.box(x0, y0 + 1, 2, 1, 3, 9, teal, material: .wood)
        stack.box(x0, y0 + 4, 2, 1, 2, 4, teal, material: .wood)
        stack.box(x0, y0 + 4, 6, 1, 2, 2, pane, material: .glass, emission: glow)
        stack.box(x0, y0 + 4, 8, 1, 2, 3, teal, material: .wood)
        stack.box(x0, y0 + 6, 2, 1, 3, 9, teal, material: .wood)
        stack.box(x0 + 1, y0 + 1, 2, 8, 8, 9, teal, material: .wood)
        stack.box(x0 + 9, y0 + 1, 2, 1, 8, 9, teal, material: .wood)
        stack.box(x0 + 1, y0 + 9, 2, 8, 1, 9, teal, material: .wood)
        // Awning: three sloping rows of red and cream stripes.
        for row in 1...3 {
            for x in stride(from: x0, to: x0 + 10, by: 2) {
                stack.box(x, y0 - row, 11 - row, 2, 1, 1, ((x - x0) / 2).isMultiple(of: 2) ? 0xC44B3A : 0xF1E6CF)
            }
        }
        stack.box(x0 - 1, y0 - 1, 11, 12, 12, 1, 0xB04A3A, material: .slate)
        stack.box(x0, y0, 12, 10, 10, 1, 0x9A3E30, material: .slate)
        stack.box(x0 + 2, y0 + 2, 13, 6, 6, 1, 0x9A3E30, material: .slate)
        // Ferry sign on the ridge.
        stack.box(x0 + 1, y0 + 4, 14, 8, 1, 3, 0xF3EBD8, material: .wood)
        for x in [x0 + 2, x0 + 4, x0 + 6] { stack.box(x, y0 + 3, 15, 1, 1, 1, 0x2F4A78) }
        return stack
    }
}

extension CityRenderer {
    /// Layer the low quay, booth and lantern independently so a walking
    /// passenger can pass behind the booth but in front of the quay.
    func enqueueVoxelWaterfront(queue: inout CityLiveQueue, visibleRect: CGRect, lighting: CityLighting.Sample,
                                ferryDocked: Bool) {
        guard let voxelFrame else { return }
        typealias Port = CityVoxelWaterfront
        guard visibleRect.intersects(Port.projectedBounds) else { return }
        let origin = IsoProjection.project(Port.pivot.x, Port.pivot.y, 0)
        let lights = Port.lanternLights
        let emissionStep = min(8, Int((voxelFrame.localIntensity * 8).rounded()))
        let (quay, booth, lamp) = (Port.quayBox, Port.boothBox, Port.lanternBox)
        let lit = voxelFrame.sample.night > 0.25
        let caster = shadowPainter(lighting)
        queue.shadows.add { ctx in
            caster.drawVoxel(context: &ctx, key: "prop.port.booth.0", at: origin, angle: Port.angle, scale: Port.scale) {
                Port.booth(lit: false)
            }
        }
        queue.enqueue(CitySceneEntity(
            id: "ferry-port", layer: .world, anchor: CityWorldAnchor(x: Port.pivot.x, y: Port.pivot.y, z: 0),
            sortKey: quay.centroidKey, box: quay, hitTarget: .ferryPier, hitsProjectedBox: true
        )) { [self] ctx in
            drawVoxel(context: &ctx, key: "prop.port.quay", at: origin, angle: Port.angle, scale: Port.scale,
                      extraLights: lights, nearbyLights: false, build: Port.quay)
            if ferryDocked {
                drawVoxel(context: &ctx, key: "prop.port.moorings", at: origin, angle: Port.angle, scale: Port.scale,
                          extraLights: lights, nearbyLights: false) {
                    CityVoxelWatercraft.moorings(deckEdge: Port.deckEdge(atX:), hullSide: Port.hullSideY)
                }
            }
        }
        queue.enqueue(CitySceneEntity(id: "ferry-port-lantern", sortKey: lamp.centroidKey, box: lamp,
                                      hitTarget: .ferryPier, hitsProjectedBox: true)) { [self] ctx in
            drawVoxel(context: &ctx, key: "prop.port.lantern.\(emissionStep)", at: origin, angle: Port.angle,
                      scale: Port.scale, extraLights: lights, nearbyLights: false) {
                Port.lantern(emission: UInt8(emissionStep * 30))
            }
        }
        queue.enqueue(CitySceneEntity(id: "ferry-ticket-booth", sortKey: booth.centroidKey, box: booth,
                                      hitTarget: .ferryTicketBooth, hitsProjectedBox: true)) { [self] ctx in
            drawVoxel(context: &ctx, key: "prop.port.booth.\(lit ? 1 : 0)", at: origin, angle: Port.angle,
                      scale: Port.scale, extraLights: lights, nearbyLights: false) {
                Port.booth(lit: lit)
            }
        }
    }

    /// Lantern pool for the world light field.
    func gatherWaterfrontLights(into field: CityVoxelFrame, visible: CGRect) {
        let p = CityVoxelWaterfront.lanternPoint
        guard visible.contains(IsoProjection.project(p.x, p.y, p.z)) else { return }
        field.emit(SIMD3(Float(p.x), Float(p.y), Float(p.z)), CityVoxelWaterfront.lanternLightColor,
                   Float(CityVoxelWaterfront.lanternLightRadius), Float(CityVoxelWaterfront.lanternLightPower))
    }

    /// Rings spreading from the landing-stage piles, on the water layer.
    func drawVoxelPortRipples(context: inout GraphicsContext, time: TimeInterval, visibleRect: CGRect) {
        typealias Port = CityVoxelWaterfront
        let ink = CalmCityStyle.ink.color
        for (index, x) in Port.pileXs.enumerated() {
            let foot = Port.world(CGFloat(x) + 1, CGFloat(Port.deckEdge(atX: x)) - 1)
            let center = IsoProjection.project(foot.x, foot.y, CityWaterline.surfaceZ)
            guard visibleRect.contains(center) else { continue }
            let phase = reduceMotion ? 0.4 : time / 2.6 + Double(index) * 0.37
            for ring in 0..<2 {
                let progress = CGFloat((phase + Double(ring) * 0.5).truncatingRemainder(dividingBy: 1))
                let radius = 0.12 + 0.26 * progress
                let rx = radius * IsoProjection.s * 1.414_213_562, ry = radius * IsoProjection.fy * 1.414_213_562
                let grid = CityPixelGrid.detail
                var wake = Path()
                for side: CGFloat in [-1, 1] {
                    let y = center.y + side * ry
                    grid.addLine(&wake, from: CGPoint(x: center.x - rx * 0.6, y: y),
                                 to: CGPoint(x: center.x + rx * 0.6, y: y))
                    grid.addCell(&wake, at: CGPoint(x: center.x + side * rx, y: center.y))
                }
                context.fill(wake, with: .color(ink.opacity(0.16 * Double(1 - progress * 0.8))))
            }
        }
    }
}

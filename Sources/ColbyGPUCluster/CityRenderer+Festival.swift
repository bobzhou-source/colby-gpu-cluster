import SwiftUI

/// Courtyard festival string lights for citadel-era plots: pixel-snapped
/// catenary strands on timber poles along the plot's two street edges, with
/// alternating amber and gold bulbs and one soft warm pool per edge.
extension CityRenderer {
    nonisolated static let festivalPoleHeight: CGFloat = 2.3
    nonisolated static let festivalSag: CGFloat = 0.42
    /// String lights switch on once dusk is this deep.
    nonisolated static let festivalNightThreshold = 0.25

    /// Poles stand this far inside the slab rim, so their bases (half 0.14)
    /// stay rim-side of the curb-car strip that ends 0.45 inside the front edge.
    nonisolated static let festivalPoleInset: CGFloat = 0.28

    /// Strands as pole-to-pole spans: front edge (left, middle, right) and
    /// right edge (back, middle, front). Every span starts at its own pole;
    /// only the span closing on the front-right corner also plants that pole.
    nonisolated static func festivalSpans(for plot: CityPlot) -> [(a: CGPoint, b: CGPoint, closes: Bool)] {
        let inset = festivalPoleInset
        let left = plot.x + inset, right = plot.x + plot.w - inset
        let back = plot.y + inset, front = plot.y + plot.d - inset
        let corner = CGPoint(x: right, y: front)
        let frontMiddle = CGPoint(x: (left + right) / 2, y: front)
        let sideMiddle = CGPoint(x: right, y: (back + front) / 2)
        return [
            (CGPoint(x: left, y: front), frontMiddle, false),
            (frontMiddle, corner, true),
            (CGPoint(x: right, y: back), sideMiddle, false),
            (sideMiddle, corner, false),
        ]
    }

    /// Strand brightness in 0...1: plot strength (fading through a wind-down)
    /// times a dusk ramp above the night threshold.
    nonisolated static func festivalGlow(strength: Double, night: Double) -> Double {
        let dusk = min(1, max(0, (night - festivalNightThreshold) / 0.2))
        return min(1, max(0, strength)) * dusk
    }

    func enqueueFestivalLights(queue: inout CityLiveQueue, plan: CityRenderPlan, frame: CityFrameState,
                               sample: CityPalette.Sample, band: ZoomBand) {
        guard let voxelFrame, band != .province, sample.night > Self.festivalNightThreshold,
              !frame.festivalLights.isEmpty else { return }
        let pixel = IsoProjection.s / CitySpriteAtlas.groundTexelsPerWorldUnit * CGFloat(voxelFrame.rasterStride)
        let plotZ = CityScale.plotSlabHeight
        let top = plotZ + Self.festivalPoleHeight
        let celebration = frame.directives.celebrationPulse
        let beat = reduceMotion || celebration == 0 ? 0 : voxelFrame.time * 6.5
        for plot in plan.visiblePlots where !plot.isCivic && !power.brownout(plot.id) {
            guard let strength = frame.festivalLights[plot.id] else { continue }
            let glow = Self.festivalGlow(strength: strength, night: sample.night)
            guard glow > 0.01 else { continue }
            let seed = Int(CityRandom.stringHash(plot.id) % 2)
            for (index, span) in Self.festivalSpans(for: plot).enumerated() {
                let box = CityWorldBox(
                    x: min(span.a.x, span.b.x) - 0.12, y: min(span.a.y, span.b.y) - 0.12,
                    w: abs(span.b.x - span.a.x) + 0.24, d: abs(span.b.y - span.a.y) + 0.24,
                    z0: plotZ, z1: top + 0.2
                )
                let bounds = box.projectedBounds.insetBy(dx: -2, dy: -2)
                guard plan.visibleRect.intersects(bounds) else { continue }
                let phase = beat + Double(seed + index) * 1.6
                let twinkle = celebration == 0 ? 0 : celebration * (0.5 + 0.5 * sin(phase))
                queue.enqueue(CitySceneEntity(
                    id: "festival-\(plot.id)-\(index)", layer: .world,
                    anchor: CityWorldAnchor(x: box.minX, y: box.minY, z: plotZ), sortKey: box.centroidKey,
                    box: box, projectedVisualBounds: bounds
                )) { context in
                    Self.drawFestivalSpan(context: &context, a: span.a, b: span.b, closes: span.closes,
                                          top: top, pixel: pixel, glow: glow, twinkle: twinkle, seed: seed + index)
                }
            }
        }
    }

    /// One warm pool per lit edge, under the middle of each strand run.
    func gatherFestivalLights(into field: CityVoxelFrame, plan: CityRenderPlan) {
        guard field.sample.night > Self.festivalNightThreshold, !field.festivalLights.isEmpty else { return }
        for plot in plan.lightPlots where !plot.isCivic && !power.brownout(plot.id) {
            guard let strength = field.festivalLights[plot.id] else { continue }
            let glow = Self.festivalGlow(strength: strength, night: field.sample.night)
            guard glow > 0.01 else { continue }
            let z = Float(CityScale.plotSlabHeight + Self.festivalPoleHeight - Self.festivalSag)
            let inset = Self.festivalPoleInset
            let intensity = Float(glow * (0.85 + 0.30 * field.directives.celebrationPulse))
            field.emit(SIMD3(Float(plot.x + plot.w / 2), Float(plot.y + plot.d - inset), z), 0xffc46a, 3.6, intensity)
            field.emit(SIMD3(Float(plot.x + plot.w - inset), Float(plot.y + plot.d / 2), z), 0xffc46a, 3.6, intensity)
        }
    }

    private static let festivalWire = Color(red: 0.17, green: 0.14, blue: 0.13)
    private static let festivalPole = Color(red: 0.36, green: 0.24, blue: 0.18)
    private static let festivalCap = Color(red: 0.68, green: 0.47, blue: 0.27)
    private static let festivalDull = Color(red: 0.52, green: 0.40, blue: 0.27)
    private static let festivalAmber = Color(red: 1.0, green: 0.70, blue: 0.28)
    private static let festivalGold = Color(red: 1.0, green: 0.84, blue: 0.42)
    private static let festivalHalo = Color(red: 1.0, green: 0.77, blue: 0.42)

    private static func drawFestivalSpan(context: inout GraphicsContext, a: CGPoint, b: CGPoint, closes: Bool,
                                         top: CGFloat, pixel: CGFloat, glow: Double, twinkle: Double, seed: Int) {
        func snap(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x / pixel).rounded(.down) * pixel, y: (p.y / pixel).rounded(.down) * pixel)
        }
        func point(_ t: CGFloat) -> CGPoint {
            let z = top - festivalSag * 4 * t * (1 - t)
            return snap(IsoProjection.project(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, z))
        }
        var poles = Path(), caps = Path()
        for pole in closes ? [a, b] : [a] {
            let foot = snap(IsoProjection.project(pole.x, pole.y, CityScale.plotSlabHeight))
            let head = snap(IsoProjection.project(pole.x, pole.y, top + 0.1))
            poles.addRect(CGRect(x: foot.x - pixel, y: head.y, width: 2 * pixel, height: foot.y - head.y))
            caps.addRect(CGRect(x: head.x - 2 * pixel, y: head.y - pixel, width: 4 * pixel, height: 2 * pixel))
        }
        context.fill(poles, with: .color(festivalPole))
        context.fill(caps, with: .color(festivalCap))

        let start = point(0), end = point(1), middle = point(0.5)
        let reach = max(abs(end.x - start.x), abs(end.y - start.y), abs(middle.y - start.y))
        let steps = max(2, Int(reach / pixel) * 2)
        var wire = Path()
        var last = CGPoint(x: CGFloat.nan, y: 0)
        for step in 0...steps {
            let p = point(CGFloat(step) / CGFloat(steps))
            guard p != last else { continue }
            wire.addRect(CGRect(x: p.x, y: p.y, width: pixel, height: pixel))
            last = p
        }
        context.fill(wire, with: .color(festivalWire.opacity(0.92)))

        let length = hypot(b.x - a.x, b.y - a.y)
        let count = max(2, Int(length / 0.42))
        var amber = Path(), gold = Path(), halo = Path()
        for index in 1..<count {
            let p = point(CGFloat(index) / CGFloat(count))
            let bulb = CGRect(x: p.x, y: p.y + pixel, width: 2 * pixel, height: 2 * pixel)
            if (index + seed).isMultiple(of: 2) { amber.addRect(bulb) } else { gold.addRect(bulb) }
            halo.addEllipse(in: bulb.insetBy(dx: -4 * pixel, dy: -3 * pixel))
        }
        context.fill(amber, with: .color(festivalDull))
        context.fill(gold, with: .color(festivalDull))
        var lit = context
        lit.blendMode = .plusLighter
        lit.fill(halo, with: .color(festivalHalo.opacity((0.4 + 0.24 * twinkle) * glow)))
        context.fill(amber, with: .color(festivalAmber.opacity(glow * (1 - 0.35 * twinkle))))
        context.fill(gold, with: .color(festivalGold.opacity(min(1, glow * (1 + 0.45 * twinkle)))))
    }
}

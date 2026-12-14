import SwiftUI

/// Courtyard festival lights: each catenary is one shaded voxel model,
/// shared by equal spans along both street edges.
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
                let length = CityScale.texels(abs(span.b.x - span.a.x) + abs(span.b.y - span.a.y))
                let angle = span.a.x == span.b.x ? 4 : 0
                let phaseIndex = (seed + index) & 1
                let amber = Int((glow * (1 - 0.35 * twinkle) * 4).rounded())
                let gold = Int((min(1, glow * (1 + 0.45 * twinkle)) * 4).rounded())
                let origin = IsoProjection.project(span.a.x, span.a.y, plotZ)
                queue.enqueue(CitySceneEntity(
                    id: "festival-\(plot.id)-\(index)", layer: .world,
                    anchor: CityWorldAnchor(x: span.a.x, y: span.a.y, z: plotZ), sortKey: box.centroidKey,
                    box: box, projectedVisualBounds: bounds
                )) { context in
                    let key = "festival:\(length):\(span.closes):\(phaseIndex):\(amber):\(gold)"
                    drawVoxel(context: &context, key: key, at: origin, angle: angle, surfaceZ: plotZ,
                              nearbyLights: false) {
                        Self.festivalSpan(length: length, closes: span.closes, phase: phaseIndex,
                                          amber: amber, gold: gold)
                    }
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

    /// The wire, sockets and hangers share a height function. Merge adjacent
    /// steps so a long horizontal run costs a single rasterized box.
    nonisolated static func festivalSpan(length: Int, closes: Bool, phase: Int,
                                          amber: Int, gold: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let top = CityScale.texels(festivalPoleHeight)
        let sag = CityScale.texels(festivalSag)
        func pole(_ x: Int) {
            stack.box(x - 3, -3, 0, 6, 6, top + 2, 0x885942, material: .wood)
            stack.box(x - 4, -4, 0, 8, 8, 6, 0x554C48, material: .metal)
            stack.box(x - 3, 2, 6, 1, 1, top - 8, 0xA47750, material: .wood)
            stack.box(x - 3, -3, top - 2, 6, 6, 3, 0x715845, material: .metal)
            stack.box(x - 3, -3, top + 2, 6, 6, 2, 0xC59156, material: .wood)
        }
        pole(0)
        if closes { pole(length) }
        func height(_ x: Int) -> Int {
            let t = Double(x) / Double(length)
            return top - 2 * Int((Double(sag * 2) * t * (1 - t)).rounded())
        }
        var start = 0
        while start < length {
            let z = height(start)
            var end = start + 1
            while end < length && height(end) == z { end += 1 }
            // One overlapping texel bonds neighboring risers instead of leaving
            // a corner-only contact at every two-texel change in height.
            let join = end < length ? 1 : 0
            stack.box(start, -1, z - 1, end - start + join, 2, 3, 0x41363A, material: .metal)
            start = end
        }
        let count = max(2, length / CityScale.texels(0.42))
        for index in 1..<count {
            let x = length * index / count
            let z = height(x)
            let warm = (index + phase).isMultiple(of: 2)
            let emission = UInt8((warm ? amber : gold) * 255 / 4)
            stack.box(x - 1, -1, z - 4, 2, 2, 4, 0x675044, material: .metal)
            stack.box(x - 3, -3, z - 8, 6, 6, 4, warm ? 0xFFAF45 : 0xFFDA74,
                      material: .glass, emission: emission)
            stack.box(x - 2, -2, z - 10, 4, 4, 2, warm ? 0xFFC877 : 0xFFF4BB,
                      material: .glass, emission: emission)
        }
        return stack
    }
}

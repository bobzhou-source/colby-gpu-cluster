import SwiftUI

/// A finite set of ground stamps, independent of the observation time and
/// palette. All heights are measured from the site's real walking surface.
enum CitySiteSuccession {
    static let scale: CGFloat = 3

    static func ground(width w: Int, depth d: Int, civic: Bool, stage: AbandonmentStage,
                       variant: Int, foundations: [CGRect] = [], silo: CGRect? = nil) -> CityVoxelStack {
        var stack = CityVoxelStack(silhouetteInk: false)
        guard stage != .maintained, w >= 12, d >= 12 else { return stack }
        let seed = UInt32(variant) &+ 371
        var rng = CityRandom.Mulberry32(seed: seed)
        func roll(_ n: Int) -> Int { Int(rng.next() * Double(max(1, n))) }
        let moss: [UInt32] = civic ? [0x647A54, 0x738659, 0x859264, 0x9BA48B]
                                     : [0x778D56, 0x879766, 0x929D72, 0x9BA499]
        let area = w * d
        let count = switch stage {
        case .maintained: 0
        case .weathered: area / 1100
        case .overgrown: area / 360
        case .derelict: area / 240
        case .reclaimed: area / 155
        }
        for index in 0..<count {
            let a = 5 + roll(min(w / 6, 14)), b = 5 + roll(min(d / 6, 13))
            var x = 1 + roll(w - a - 1), y = 1 + roll(d - b - 1)
            if stage < .derelict && index.isMultiple(of: 3) {
                if index.isMultiple(of: 2) { x = w - a - 1 } else { y = d - b - 1 }
            }
            let edge = min(x, y, w - x - a, d - y - b)
            // The eroded civic talus stamps its own low skirts; keep the
            // legacy stage overlays on the level interior.
            if civic && edge < min(w, d) / 7 { continue }
            // At grade, fade into the existing terrain with gaps and
            // meadow-coloured flecks, never a rectangular sheet of turf.
            if stage == .reclaimed && !civic && edge < min(w, d) / 7 && roll(4) < 3 { continue }
            let tint = stage == .reclaimed && edge < min(w, d) / 5 ? moss[3] : moss[roll(3)]
            stack.box(x + a / 5, y, 0, a * 3 / 5, b, 1, tint, material: .foliage)
            stack.box(x, y + b / 4, 0, a, b / 2, 1, tint, material: .foliage)
            if stage >= .overgrown && index.isMultiple(of: 2) {
                CityVoxelRuins.tuft(&stack, x: x + a / 2, y: y + b / 2, z: 1, size: 3 + roll(4))
            }
            if stage >= .derelict && index.isMultiple(of: 11) && edge > 7 {
                CityVoxelRuins.sapling(&stack, x: x + a / 2, y: y + b / 2, z: 0, size: 9 + roll(8))
            }
            if (stage == .overgrown || stage == .derelict) && index.isMultiple(of: 5) && edge > 3 {
                CityVoxelRuins.rubbleChip(&stack, x: x + 1, y: y + 1, z: 0, seed: seed &+ UInt32(index))
            }
        }
        if stage == .reclaimed {
            for (index, foot) in foundations.enumerated() {
                CityVoxelRuins.footings(&stack, x: Int(foot.minX), y: Int(foot.minY), w: Int(foot.width), d: Int(foot.height),
                                      z: 0, unit: 1, seed: seed &+ UInt32(index) &* 829)
            }
            if let silo {
                CityVoxelRuins.siloFootings(&stack, radius: Int(silo.width / 2), x: Int(silo.midX), y: Int(silo.midY),
                                           unit: 1, seed: seed)
            }
        }
        return stack
    }
}

extension CityRenderer {
    func drawSuccession(context: inout GraphicsContext, plot: CityPlot, z: CGFloat,
                        stage: AbandonmentStage, sample: CityPalette.Sample) {
        guard stage != .maintained else { return }
        let variant = Self.byteHash(plot.id) & 3
        let scale = CitySiteSuccession.scale
        let w = CityScale.texels(plot.w / scale), d = CityScale.texels(plot.d / scale)
        let density = densityStage(for: plot)
        let layout = stage == .reclaimed ? (plot.isCivic ? plot.civicArchetype.rawValue : "\(plot.id).\(density)") : ""
        let key = "site.ground.\(w).\(d).\(stage.rawValue).\(plot.isCivic).\(variant).\(layout)"
        drawSuccessionStamp(context: &context, key: key, x: plot.x, y: plot.y, z: z, sample: sample) {
            let factor = CityScale.groundTexelsPerWorldUnit / scale
            func texels(_ rect: CGRect) -> CGRect {
                CGRect(x: rect.minX * factor, y: rect.minY * factor, width: rect.width * factor, height: rect.height * factor)
            }
            var foundations: [CGRect] = []
            var silo: CGRect?
            if stage == .reclaimed {
                if plot.isCivic {
                    foundations = plot.civicArchetype.halls.map { texels($0.footprint) }
                    silo = texels(plot.civicArchetype.silo.footprint)
                } else {
                    for building in plot.buildings where CityDensity.isRevealed(building.revealStage, at: density) {
                        foundations.append(texels(CGRect(x: building.ox, y: building.oy, width: building.bw, height: building.bd)))
                    }
                }
            }
            return CitySiteSuccession.ground(width: w, depth: d, civic: plot.isCivic, stage: stage, variant: variant,
                                            foundations: foundations, silo: silo)
        }
    }

    private func drawSuccessionStamp(context: inout GraphicsContext, key: String, x: CGFloat, y: CGFloat, z: CGFloat,
                                     sample: CityPalette.Sample, build: () -> CityVoxelStack) {
        let at = IsoProjection.project(x, y, z)
        let scale = CitySiteSuccession.scale
        if voxelFrame != nil {
            drawVoxel(context: &context, key: key, at: at, surfaceZ: z, scale: scale, nearbyLights: false, build: build)
        } else {
            let stamp = CityVoxelCache.shared.sprite(key: key, angle: 0, sample: sample, lights: [],
                                                    storm: storm, flash: false, stride: 1) { build().rasterize() }
            stamp.draw(in: context, at: at, scale: scale, frame: nil)
        }
    }
}

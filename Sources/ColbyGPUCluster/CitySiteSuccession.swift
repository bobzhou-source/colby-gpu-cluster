import SwiftUI

/// A finite set of ground stamps, independent of the observation time and
/// palette. All heights are measured from the site's real walking surface.
enum CitySiteSuccession {
    static let scale: CGFloat = 3

    static func ground(width w: Int, depth d: Int, civic: Bool, stage: AbandonmentStage,
                       variant: Int) -> CityVoxelStack {
        var stack = CityVoxelStack(silhouetteInk: false)
        guard stage != .maintained else { return stack }
        var rng = CityRandom.Mulberry32(seed: UInt32(variant) &+ 371)
        func roll(_ n: Int) -> Int { Int(rng.next() * Double(n)) }
        let moss: [UInt32] = civic ? [0x50694F, 0x5C7952, 0x748C55, 0x819359]
                                     : [0x6E934D, 0x789F58, 0x92AA55, 0xA6B963]
        let wild = stage.removesBuildings
        let base = wild ? 2 : 0
        if wild {
            stack.box(0, 0, 0, w, d, base, moss[0], material: .foliage)
            // Grassy lips hang over the coping. The meadow never extends
            // into a street; civic moss can trail down the exposed basalt.
            for i in 0..<max(w, d) / 5 {
                let trail = civic ? 4 + roll(15) : 1 + roll(3)
                let side = i.isMultiple(of: 2)
                stack.box(side ? w - 2 : roll(w - 7), side ? roll(d - 7) : d - 2,
                          -trail, side ? 2 : 7, side ? 7 : 2, trail + base, moss[roll(3)], material: .foliage)
            }
        }
        let area = w * d
        let count = switch stage {
        case .maintained: 0
        case .weathered: area / 950
        case .overgrown: area / 280
        case .derelict: area / 180
        case .reclaimed: area / 115
        }
        for index in 0..<count {
            let a = 4 + roll(min(w / 6, 16)), b = 4 + roll(min(d / 6, 14))
            var x = roll(w - a), y = roll(d - b)
            if !wild && index.isMultiple(of: 2) {
                if index.isMultiple(of: 4) { x = w - a } else { y = d - b }
            }
            let tint = moss[roll(moss.count)]
            stack.box(x, y, base, a, b, 1, tint, material: .foliage)
            stack.box(x + a / 4, y + 1, base + 1, a / 2, b - 2, 1, tint, material: .foliage)
            if stage != .weathered {
                let stalk = 2 + roll(wild ? 6 : 4)
                stack.box(x + 1, y + 2, base + 1, 2, 2, stalk, moss[1], material: .foliage)
                stack.box(x + 3, y + 2, base + 1, 1, 2, stalk - 1, moss[3], material: .foliage)
                if !civic && index.isMultiple(of: 4) {
                    let petals: UInt32 = index.isMultiple(of: 8) ? 0xF8CC68 : 0xFFF2D5
                    stack.box(x + 1, y + 2, base + stalk + 1, 2, 2, 2, petals, material: .foliage)
                }
            }
        }
        // An eroded perimeter with a doorway and a broken return. The last
        // masonry vanishes from GPU lots; CPU footings stay in the riverbed.
        if stage == .derelict || (civic && stage == .reclaimed) {
            let tall = stage == .derelict
            let x0 = w / 5, y0 = d / 5, x1 = w - x0, y1 = d - y0
            for side in 0..<4 {
                let alongX = side.isMultiple(of: 2)
                let span = alongX ? x1 - x0 : y1 - y0
                for offset in stride(from: 0, to: span, by: 10) {
                    if side == 2 && abs(offset - span / 2) < 12 { continue }
                    if roll(7) == 0 { continue }
                    let x = alongX ? x0 + offset : (side == 1 ? x0 : x1)
                    let y = alongX ? (side == 0 ? y0 : y1) : y0 + offset
                    let h = tall ? 6 + roll(10) + (offset < 22 ? 12 : 0) : 2 + roll(4)
                    let stone: UInt32 = roll(2) == 0 ? 0x858376 : 0x918E7D
                    stack.box(x, y, base, alongX ? 9 : 5, alongX ? 5 : 9, h, stone, material: .stone)
                    stack.box(x, y, base + h, alongX ? 9 : 5, alongX ? 5 : 9, 2, moss[roll(3)], material: .foliage)
                }
            }
        }
        return stack
    }

    /// Rooted vines climb both exposed faces of each standing pavilion.
    static func ivy(width w: Int, depth d: Int, height h: Int) -> CityVoxelStack {
        var stack = CityVoxelStack(silhouetteInk: false)
        for side in [false, true] {
            let span = side ? d : w
            for run in 0..<4 {
                let x = (run + 1) * span / 5
                let top = h * (run == 0 ? 9 : 4 + run) / 10
                for z in stride(from: 0, to: top, by: 4) {
                    let bend = (z / 12 + run) % 3 - 1
                    let reach = 3 + (run + z) % 5
                    let color: UInt32 = z + 7 >= top ? 0x96A450 : z.isMultiple(of: 8) ? 0x6D8449 : 0x537345
                    stack.box(side ? w - 1 : x + bend, side ? x + bend : d - 1, z,
                              side ? 3 : reach, side ? reach : 3, 5, color, material: .foliage)
                }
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
        let key = "site.ground.\(w).\(d).\(stage.rawValue).\(plot.isCivic).\(variant)"
        drawSuccessionStamp(context: &context, key: key, x: plot.x, y: plot.y, z: z, sample: sample) {
            CitySiteSuccession.ground(width: w, depth: d, civic: plot.isCivic, stage: stage, variant: variant)
        }
    }

    func drawSiteIvy(context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec,
                     sample: CityPalette.Sample) {
        let scale = CitySiteSuccession.scale
        let w = CityScale.texels(building.bw / scale), d = CityScale.texels(building.bd / scale)
        let h = CityScale.texels(min(building.h, Self.maxBuildingWorldHeight) / scale)
        drawSuccessionStamp(context: &context, key: "site.ivy.\(w).\(d).\(h)",
                            x: plot.x + building.ox, y: plot.y + building.oy, z: CityScale.plotSlabHeight,
                            sample: sample) { CitySiteSuccession.ivy(width: w, depth: d, height: h) }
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

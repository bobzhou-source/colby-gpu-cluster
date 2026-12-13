import SwiftUI

extension CityRenderer {
    /// Sprite-style lots have no live voxel frame. Keep their ruined stamps on
    /// the same palette, sampling grid and shaded cache as the voxel renderer.
    func drawRuinStamp(context: inout GraphicsContext, key: String, at point: CGPoint,
                       sample: CityPalette.Sample, build: () -> CityVoxelStack) {
        let stride = 2
        let stamp = CityVoxelCache.shared.sprite(key: "\(key)@\(stride)", angle: 0, sample: sample, lights: [],
                                                storm: storm, flash: false) {
            build().rasterize(stride: stride)
        }
        let pitch = IsoProjection.s * CGFloat(stride) / CityScale.groundTexelsPerWorldUnit
        let rect = CGRect(x: point.x - stamp.anchor.x * pitch, y: point.y - stamp.anchor.y * pitch,
                          width: CGFloat(stamp.image.width) * pitch, height: CGFloat(stamp.image.height) * pitch)
        context.draw(Image(decorative: stamp.image, scale: 1).interpolation(.none), in: rect)
    }

    /// Fractured flags and broken rim faces are continuous with one another.
    /// They paint before the podium's receiver shadows, not over the buildings.
    func drawRuinPodium(context: inout GraphicsContext, plot: CityPlot, z: CGFloat, sample: CityPalette.Sample) {
        let seed = CityRandom.stringHash(plot.id)
        var seams = Path(), exposed = Path(), gravel = Path()
        for side in [false, true] {
            let length = side ? plot.d : plot.w
            let depth = side ? plot.w : plot.d
            let fraction = CGFloat(side ? (seed >> 7) % 15 : seed % 17) / 100
            let start = length * ((side ? 0.28 : 0.54) + fraction)
            let scale = min(1.65, length * 0.14, depth * 0.18)
            func point(_ u: CGFloat, _ v: CGFloat, _ h: CGFloat = 0) -> CGPoint {
                side ? IsoProjection.project(plot.x + plot.w - v * scale, plot.y + start + u * scale, z + h)
                     : IsoProjection.project(plot.x + start + u * scale, plot.y + plot.d - v * scale, z + h)
            }
            // Uneven broken edge reveals the dark stone underneath the flags.
            let lip = point(-0.45, 0), gap = point(0.32, 0.26), end = point(0.71, 0)
            exposed.addLines([lip, point(-0.12, 0.37), gap, end,
                              point(0.55, 0, -z * 0.70), point(-0.18, 0, -z * 0.46)])
            exposed.closeSubpath()
            seams.addLines([gap, point(0.06, 0.75), point(0.33, 1.10), point(-0.14, 1.55), point(-0.02, 1.96)])
            seams.addLines([point(0.33, 1.10), point(0.72, 1.28), point(0.85, 1.61)])
            for chip in 0..<3 {
                let u = -0.42 + CGFloat(chip) * 0.37
                let v = 0.23 + CGFloat(chip % 2) * 0.42
                gravel.addLines([point(u, v), point(u + 0.14, v + 0.08), point(u + 0.10, v + 0.22), point(u - 0.06, v + 0.10)])
                gravel.closeSubpath()
            }
        }
        let fracture = nightified(RGB(r: 71, g: 66, b: 69), sample: sample, attenuation: 0.72)
        context.fill(exposed, with: .color(fracture))
        context.stroke(seams, with: .color(fracture.opacity(0.84)),
                       style: StrokeStyle(lineWidth: 1.0, lineCap: .round, lineJoin: .round))
        context.fill(gravel, with: .color(nightified(RGB(r: 114, g: 107, b: 95), sample: sample)))
    }

    func drawRuinAsh(context: inout GraphicsContext, at mouth: CGPoint, seed: UInt32,
                     sample: CityPalette.Sample, time: TimeInterval, wind: Double) {
        // Broken roofs vent ash from the cavity instead of active chimney
        // steam. Small particulate clusters stay attached to their source.
        let ash = nightified(RGB(r: 238, g: 223, b: 193), sample: sample, attenuation: 0.18)
        let period = 5.6
        let clock = reduceMotion ? 0 : time.truncatingRemainder(dividingBy: period) / period
        let offset = Double(seed % 89) / 89
        for wisp in 0..<11 {
            let raw = clock + offset + Double(wisp) / 11
            let phase = raw - floor(raw)
            let opacity = sin(phase * .pi) * (0.53 - phase * 0.29)
            let sweep = 2.8 * (sin(phase * 6 + Double(wisp)) - sin(Double(wisp)))
            let x = mouth.x + CGFloat(sweep + (8 + wind * 21) * phase * phase)
            let y = mouth.y - CGFloat(phase) * 53
            let unit = 1.1 + CGFloat(phase) * 2.6
            var cluster = Path()
            cluster.addRect(CGRect(x: x - unit, y: y, width: unit * 3, height: unit))
            cluster.addRect(CGRect(x: x, y: y - unit, width: unit * 2, height: unit * 2))
            cluster.addRect(CGRect(x: x + unit * 2, y: y - unit * 2, width: unit, height: unit))
            context.fill(cluster, with: .color(ash.opacity(opacity)))
        }
    }
}

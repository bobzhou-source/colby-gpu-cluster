import SwiftUI
import simd

/// World-space emitters live only for the duration of the depth pass. Keep their
/// coordinates in texels, and translate to the exact sprite pivot at lookup.
@MainActor
final class CityVoxelFrame {
    let sample: CityPalette.Sample
    let lighting: CityLighting.Sample
    let mood: ClusterMood
    let identity: ClusterIdentity
    let time: TimeInterval
    let flash: Bool
    /// Sample the same surfaces less densely when several native texels
    /// fall inside one display pixel. Zoom never changes the model itself.
    let rasterStride: Int
    let interacting: Bool
    var storm: Bool { mood.tier == .storm }
    private static let density = Float(CitySpriteAtlas.groundTexelsPerWorldUnit)
    private static let cellSize = density * 8
    private var cells: [SIMD2<Int>: [CityPixelLight]] = [:]
    private var pools: [(light: CityPixelLight, bounds: CGRect)] = []

    init(sample: CityPalette.Sample, frame: CityFrameState, time: TimeInterval, flash: Double,
         cameraScale: CGFloat, interacting: Bool) {
        self.interacting = interacting
        rasterStride = cameraScale < 0.8 ? 6 : cameraScale < 1.6 ? 3 : cameraScale < 3 ? 2 : 1
        self.sample = sample
        lighting = CityLighting.sample(palette: sample)
        mood = frame.mood
        identity = frame.identity
        self.time = time
        self.flash = flash > 0.04
    }

    private func cell(_ v: Float) -> Int { Int(floor(v / Self.cellSize)) }

    func add(_ light: CityPixelLight) {
        let p = light.position, r = light.radius
        let reach = r + 4 * Self.density
        for y in cell(p.y - reach)...cell(p.y + reach) {
            for x in cell(p.x - reach)...cell(p.x + reach) {
                cells[SIMD2(x, y), default: []].append(light)
            }
        }
        if p.z < r + Self.density {
            let unit = CGFloat(Self.density)
            pools.append((light, CGRect(x: CGFloat(p.x - r) / unit, y: CGFloat(p.y - r) / unit,
                                        width: CGFloat(2 * r) / unit, height: CGFloat(2 * r) / unit)))
        }
    }

    func lights(at point: CGPoint, extent: Float = 1.8) -> [CityPixelLight] {
        let w = IsoProjection.unproject(point)
        let pivot = SIMD3(Float(w.x), Float(w.y), 0) * Self.density
        guard let nearby = cells[SIMD2(cell(pivot.x), cell(pivot.y))] else { return [] }
        var result: [CityPixelLight] = []
        var scores = SIMD4<Float>(repeating: 0)
        for source in nearby {
            let delta = source.position - pivot
            let reach = source.radius + extent * Self.density
            let distance2 = delta.x * delta.x + delta.y * delta.y
            guard distance2 < reach * reach else { continue }
            let score = source.intensity * (1 - distance2 / (reach * reach))
            let slot = result.count < 4 ? result.count : scores.indices.min { scores[$0] < scores[$1] }!
            guard score > scores[slot] else { continue }
            scores[slot] = score
            let relative = CityPixelLight(position: delta, color: source.color, radius: source.radius, intensity: source.intensity)
            if slot == result.count { result.append(relative) } else { result[slot] = relative }
        }
        return result
    }

    /// Cross-section of a spherical light at the receiver's height. The
    /// squared falloff factors into a scalar and a reusable pixel stamp.
    func drawPools(context: inout GraphicsContext, on plot: CityPlot? = nil) {
        guard !pools.isEmpty else { return }
        var canvas = context
        canvas.blendMode = .screen
        let z: CGFloat = plot == nil ? 0 : 0.7
        var clipped = false
        let pad = plot.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.d) }
        for (light, bounds) in pools {
            if let pad {
                guard bounds.intersects(pad) else { continue }
                if !clipped {
                    var mask = Path()
                    mask.addLines([IsoProjection.project(pad.minX, pad.minY, z), IsoProjection.project(pad.maxX, pad.minY, z),
                                   IsoProjection.project(pad.maxX, pad.maxY, z), IsoProjection.project(pad.minX, pad.maxY, z)])
                    mask.closeSubpath()
                    canvas.clip(to: mask)
                    clipped = true
                }
            }
            let vertical = (light.position.z - Float(z) * Self.density) / light.radius
            let section = 1 - vertical * vertical
            guard section > 0 else { continue }
            let opacity = Double(section * section * light.intensity) * lighting.localLightIntensity * 0.56
            guard opacity > 0.012 else { continue }
            let radius = bounds.width * 0.5 * CGFloat(sqrt(2 * section))
            let cx = IsoProjection.project(bounds.midX, bounds.midY, z)
            let rx = radius * IsoProjection.s, ry = radius * IsoProjection.fy
            canvas.opacity = min(0.78, opacity)
            canvas.draw(Self.stamp(light.color), in: CGRect(x: cx.x - rx, y: cx.y - ry, width: 2 * rx, height: 2 * ry))
        }
    }

    private static var stamps: [UInt32: Image] = [:]

    private static func stamp(_ color: UInt32) -> Image {
        if let image = stamps[color] { return image }
        let n = 65
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let dx = Float(x - 32) / 32, dy = Float(y - 32) / 32
                let f = max(0, 1 - dx * dx - dy * dy)
                let alpha = UInt32((f * f * 15).rounded()) * 17
                let i = (y * n + x) * 4
                for channel in 0..<3 {
                    bytes[i + channel] = UInt8(((color >> (16 - 8 * channel)) & 255) * alpha / 255)
                }
                bytes[i + 3] = UInt8(alpha)
            }
        }
        let image = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        let stamp = Image(decorative: image, scale: 1).interpolation(.none)
        stamps[color] = stamp
        return stamp
    }
}

extension CityRenderer {
    func gatherLights(into field: CityVoxelFrame, plan: CityRenderPlan, band: ZoomBand, chasm: CGRect?,
                      frame: CityFrameState, date: Date, kaiju: CityWhimsy.KaijuPose) {
        let density = Float(CitySpriteAtlas.groundTexelsPerWorldUnit)
        let visible = plan.visibleRect.insetBy(dx: -55, dy: -55)
        func emit(_ p: SIMD3<Float>, _ color: UInt32, _ radius: Float, _ power: Float) {
            field.add(CityPixelLight(position: p * density, color: color, radius: radius * density, intensity: power))
        }
        func carLights(_ car: CityVehicle, hazard: Bool = false) {
            guard visible.contains(IsoProjection.project(car.x, car.y)) else { return }
            CityVoxelVehicles.forEachLight(for: car, hazardOn: hazard, emit)
        }
        if band != .province {
            for lamp in scape.lamps where visible.contains(IsoProjection.project(lamp.0, lamp.1)) && !isCivicRoadPoint(lamp, chasm: chasm) {
                emit(SIMD3(Float(lamp.0), Float(lamp.1), CityVoxelProps.lanternLightHeight),
                     CityVoxelProps.lanternLightColor, 5.4, 1.15)
            }
            for (index, car) in frame.vehicles.queue.enumerated() {
                carLights(car, hazard: CityVoxelVehicles.hazardIsOn(at: date, reduceMotion: reduceMotion, index: index))
            }
        }
        for plot in plan.visiblePlots where !plot.isCivic {
            for building in visiblePavilions(for: plot) {
                let p = CityVoxelBuildings.origin(plot: plot, building: building)
                let base = SIMD3(Float(p.x), Float(p.y), 0) * density
                for light in voxelBuildingLights(for: plot, building: building, sample: field.sample) {
                    field.add(CityPixelLight(position: base + light.position, color: light.color,
                                             radius: light.radius, intensity: light.intensity))
                }
            }
            if band == .street {
                for car in frame.vehicles.commuteByPlotID[plot.id] ?? [] { carLights(car) }
            }
        }
        for car in frame.vehicles.ambient where !isCivicRoadPoint((car.x, car.y), chasm: chasm) { carLights(car) }
        let facing: Float = kaiju.heading < 0 ? -1 : 1
        let foot = SIMD3(Float(kaiju.x), Float(kaiju.y), Float(kaiju.bob))
        let power: Float = frame.kaijuRoarUntil.map { date < $0 } == true ? 1.5 : 0.9
        emit(foot + SIMD3(-1.75 * facing, 1.75 * facing, 10.6), 0x4A9BFF, 13, power)
        emit(foot + SIMD3(-2.8 * facing, 2.8 * facing, 4), 0x36BEFF, 8, power)
    }
}

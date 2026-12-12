import SwiftUI

/// Shadows can paint with the podium long before the matching wall is drawn.
/// Keep the cheap slice descriptions separate from the much larger raster cache.
@MainActor
private final class CityStackLibrary {
    static let shared = CityStackLibrary()

    final class Model {
        let stack: CityVoxelStack
        init(_ stack: CityVoxelStack) { self.stack = stack }
    }

    final class Stamp {
        let image: CGImage
        let anchor: CGPoint
        let stride: Int
        init(_ result: (image: CGImage, anchor: CGPoint), stride: Int) {
            self.stride = stride
            image = result.image
            anchor = result.anchor
        }
    }

    private let models = NSCache<NSString, Model>()
    private let shadows = NSCache<NSString, Stamp>()
    private let recent = NSCache<NSString, Stamp>()

    private init() {
        models.countLimit = 384
        shadows.totalCostLimit = 96 << 20
        recent.totalCostLimit = 96 << 20
    }

    func model(_ key: String, build: () -> CityVoxelStack) -> CityVoxelStack {
        if let model = models.object(forKey: key as NSString) { return model.stack }
        let model = Model(build())
        models.setObject(model, forKey: key as NSString)
        return model.stack
    }

    func shadow(key: String, angle: Int, lighting: CityLighting.Sample, stride: Int, build: () -> CityVoxelStack) -> Stamp? {
        let k = lighting.geometryKey
        let id = "\(key):\(angle):\(stride):\(k.shadowXQuarterUnits):\(k.shadowYQuarterUnits):\(k.intensitySixtyFourths)" as NSString
        if let hit = shadows.object(forKey: id) { return hit }
        guard let projection = model(key, build: build).shadow(lighting: lighting, angle: angle, stride: stride) else { return nil }
        let result = Stamp(projection, stride: stride)
        shadows.setObject(result, forKey: id, cost: result.image.bytesPerRow * result.image.height)
        return result
    }

    /// Reuse the last settled shading while panning, even when a moving
    /// headlight crosses a bucket boundary. Never freeze pose or position.
    func sprite(key: String, angle: Int, origin: CGPoint, frame: CityVoxelFrame,
                lightCenter: CGPoint?, scale: CGFloat, extraLights: [CityPixelLight], build: () -> CityVoxelStack) -> Stamp {
        let stride = frame.rasterStride
        let pitch = Float(scale) * Float(stride)
        let asset = "\(key)@\(stride)"
        let bucket = Int((frame.sample.t * 192).rounded())
        let offset = CitySpriteAtlas.heroLightOffset
        let ground = CGPoint(x: origin.x + offset.projected.x, y: origin.y + offset.projected.y)
        let id = "\(asset):\(angle):\(Int(ground.x)):\(Int(ground.y)):\(bucket):\(frame.storm):\(frame.flash)" as NSString
        let previous = recent.object(forKey: id)
        if frame.interacting, let previous { return previous }
        var lights = frame.lights(at: lightCenter ?? ground, extent: lightCenter == nil ? 1.8 : 4)
        if !lights.isEmpty && (pitch != 1 || lightCenter != nil || offset.worldZ != 0) {
            let center = IsoProjection.unproject(lightCenter ?? ground)
            let base = IsoProjection.unproject(ground)
            let delta = SIMD3(Float(center.x - base.x), Float(center.y - base.y), -Float(offset.worldZ))
                * Float(CitySpriteAtlas.groundTexelsPerWorldUnit)
            for i in lights.indices {
                let light = lights[i]
                lights[i] = CityPixelLight(position: (light.position + delta) / pitch, color: light.color,
                                           radius: light.radius / pitch, intensity: light.intensity, beamHeading: light.beamHeading)
            }
        }
        for light in extraLights {
            lights.append(CityPixelLight(position: light.position / Float(stride), color: light.color,
                                         radius: light.radius / Float(stride), intensity: light.intensity, beamHeading: light.beamHeading))
        }
        let result = CityVoxelCache.shared.sprite(key: asset, angle: angle, sample: frame.sample, lights: lights,
                                                 storm: frame.storm, flash: frame.flash) {
            model(key, build: build).rasterize(angle: angle, stride: stride)
        }
        if let previous, previous.image === result.image { return previous }
        let stamp = Stamp(result, stride: stride)
        recent.setObject(stamp, forKey: id, cost: result.image.bytesPerRow * result.image.height)
        return stamp
    }
}

extension CityRenderer {
    func drawVoxelShadow(context: inout GraphicsContext, key: String, at origin: CGPoint, angle: Int = 0,
                         scale: CGFloat = 1, build: () -> CityVoxelStack) {
        guard let frame = voxelFrame, frame.lighting.shadowOpacity > 0,
              let shadow = CityStackLibrary.shared.shadow(key: key, angle: angle, lighting: frame.lighting,
                                                         stride: frame.rasterStride, build: build)
        else { return }
        var canvas = context
        if frame.storm { canvas.opacity *= 0.4 }
        drawStamp(shadow, context: &canvas, at: origin, scale: scale * CGFloat(frame.rasterStride))
    }

    func drawVoxel(context: inout GraphicsContext, key: String, at origin: CGPoint, angle: Int = 0,
                   shadow: Bool = true, lightCenter: CGPoint? = nil, scale: CGFloat = 1, extraLights: [CityPixelLight] = [],
                   build: () -> CityVoxelStack) {
        guard let frame = voxelFrame else { return }
        if shadow { drawVoxelShadow(context: &context, key: key, at: origin, angle: angle, scale: scale, build: build) }
        let sprite = CityStackLibrary.shared.sprite(key: key, angle: angle, origin: origin, frame: frame,
                                                  lightCenter: lightCenter,
                                                  scale: scale, extraLights: extraLights, build: build)
        drawStamp(sprite, context: &context, at: origin, scale: scale * CGFloat(sprite.stride))
    }

    private func drawStamp(_ stamp: CityStackLibrary.Stamp, context: inout GraphicsContext, at origin: CGPoint, scale: CGFloat) {
        let pitch = IsoProjection.s * scale / CitySpriteAtlas.groundTexelsPerWorldUnit
        let rect = CGRect(x: origin.x - stamp.anchor.x * pitch, y: origin.y - stamp.anchor.y * pitch,
                          width: CGFloat(stamp.image.width) * pitch, height: CGFloat(stamp.image.height) * pitch)
        context.draw(Image(decorative: stamp.image, scale: 1).interpolation(.none), in: rect)
    }
}

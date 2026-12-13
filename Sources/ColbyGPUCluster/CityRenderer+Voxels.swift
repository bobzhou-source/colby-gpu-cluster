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
        let drawable: Image
        let anchor: CGPoint
        let stride: Int
        init(_ result: (image: CGImage, anchor: CGPoint), stride: Int) {
            self.stride = stride
            image = result.image
            drawable = Image(decorative: image, scale: 1).interpolation(.none)
            anchor = result.anchor
        }
    }

    private let models = NSCache<NSString, Model>()
    private struct ShadowKey: Hashable {
        let model: String
        let angle, stride, elevation: Int
        let layer: CityVoxelStack.ShadowLayer
        let lighting: CityLighting.GeometryKey
    }

    // Like the shaded surface cache, bound both bytes and entries. A single
    // memory-pressure purge must not force a whole city to rerasterize.
    private var shadows = CityVoxelCache.CostCache<ShadowKey, Stamp>(byteLimit: 96 << 20, countLimit: 1536)

    /// One placed sprite: its shading inputs and the ground spot that picks
    /// its nearby lights.
    private struct PlacementKey: Hashable {
        let asset: String
        let angle: Int
        let modelScale: Float
        let groundX, groundY, zBucket, timeBucket: Int
        let storm, flash: Bool
    }

    private var recent = CityVoxelCache.CostCache<PlacementKey, Stamp>(byteLimit: 96 << 20, countLimit: 8192)

    private init() {
        models.countLimit = 384
    }

    var misses: [String: Int] {
        ["shaded": CityVoxelCache.shared.shadedMisses, "shadow": shadows.misses, "placement": recent.misses]
    }

    func model(_ key: String, build: () -> CityVoxelStack) -> CityVoxelStack {
        if let model = models.object(forKey: key as NSString) { return model.stack }
        let model = Model(build())
        models.setObject(model, forKey: key as NSString)
        return model.stack
    }

    func shadow(key: String, angle: Int, lighting: CityLighting.Sample, stride: Int, elevation: Int,
                layer: CityVoxelStack.ShadowLayer, build: () -> CityVoxelStack) -> Stamp? {
        let id = ShadowKey(model: key, angle: angle & 15, stride: stride, elevation: elevation,
                           layer: layer, lighting: lighting.geometryKey)
        if let hit = shadows.value(for: id) { return hit }
        guard let projection = model(key, build: build).shadow(lighting: lighting, angle: angle, stride: stride,
                                                               elevation: elevation, layer: layer) else { return nil }
        let result = Stamp(projection, stride: stride)
        shadows.insert(result, for: id, cost: result.image.bytesPerRow * result.image.height)
        return result
    }

    /// Reuse the last settled shading while panning, even when a moving
    /// headlight crosses a bucket boundary. Never freeze pose or position.
    func sprite(key: String, angle: Int, origin: CGPoint, surfaceZ: CGFloat, frame: CityVoxelFrame,
                lightCenter: CGPoint?, scale: CGFloat, extraLights: [CityPixelLight], nearbyLights: Bool = true,
                build: () -> CityVoxelStack) -> Stamp {
        let stride = frame.stride(for: scale)
        let modelScale = Float(scale)
        let pitch = modelScale * Float(stride)
        let asset = "\(key)@\(stride)"
        let bucket = Int((frame.sample.t * 192).rounded())
        let offset = CitySpriteAtlas.heroLightOffset
        let ground = CGPoint(x: origin.x + offset.projected.x, y: origin.y + offset.projected.y)
        let zBucket = Int(((surfaceZ + offset.worldZ) * CitySpriteAtlas.groundTexelsPerWorldUnit).rounded())
        let id = PlacementKey(asset: asset, angle: angle, modelScale: modelScale, groundX: Int(ground.x),
                              groundY: Int(ground.y), zBucket: zBucket, timeBucket: bucket,
                              storm: frame.storm, flash: frame.flash)
        let previous = recent.value(for: id)
        if frame.interacting, let previous { return previous }
        var lights = nearbyLights
            ? frame.lights(at: lightCenter ?? ground, surfaceZ: surfaceZ, extent: lightCenter == nil ? 1.8 : 4)
            : []
        if !lights.isEmpty && (pitch != 1 || lightCenter != nil || offset.worldZ != 0) {
            // The lookup has already subtracted surfaceZ. Only composites
            // translate the local origin; a center and pivot at equal z
            // have the same XY difference at every elevation.
            var delta = SIMD3<Float>(0, 0, -Float(offset.worldZ))
            if let lightCenter {
                let center = IsoProjection.unproject(lightCenter)
                let base = IsoProjection.unproject(ground)
                delta.x = Float(center.x - base.x)
                delta.y = Float(center.y - base.y)
            }
            delta *= Float(CitySpriteAtlas.groundTexelsPerWorldUnit)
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
                                                 storm: frame.storm, flash: frame.flash, modelScale: modelScale) {
            model(key, build: build).rasterize(angle: angle, stride: stride, modelScale: modelScale)
        }
        if let previous, previous.image === result.image { return previous }
        let stamp = Stamp(result, stride: stride)
        recent.insert(stamp, for: id, cost: result.image.bytesPerRow * result.image.height)
        return stamp
    }
}

extension CityRenderer {
    /// Cumulative voxel cache misses by cache: shaded sprites, cast shadows
    /// and per-placement stamps.
    static var voxelCacheMisses: [String: Int] { CityStackLibrary.shared.misses }

    func drawVoxelShadow(context: inout GraphicsContext, key: String, at origin: CGPoint, angle: Int = 0,
                         scale: CGFloat = 1, elevation: Int = 0, layer: CityVoxelStack.ShadowLayer = .combined,
                         build: () -> CityVoxelStack) {
        guard let lighting = shadowLighting ?? voxelFrame?.lighting,
              let shadow = CityStackLibrary.shared.shadow(key: key, angle: angle, lighting: lighting,
                                                         stride: voxelFrame?.stride(for: scale) ?? 1, elevation: elevation,
                                                         layer: layer, build: build)
        else { return }
        drawStamp(shadow, context: &context, at: origin, scale: scale * CGFloat(shadow.stride))
    }

    func drawVoxel(context: inout GraphicsContext, key: String, at origin: CGPoint, angle: Int = 0,
                   surfaceZ: CGFloat = 0, lightCenter: CGPoint? = nil, scale: CGFloat = 1,
                   extraLights: [CityPixelLight] = [], nearbyLights: Bool = true, build: () -> CityVoxelStack) {
        if shadowLighting != nil {
            drawVoxelShadow(context: &context, key: key, at: origin, angle: angle, scale: scale, build: build)
            return
        }
        guard let frame = voxelFrame else { return }
        let sprite = CityStackLibrary.shared.sprite(key: key, angle: angle, origin: origin, surfaceZ: surfaceZ, frame: frame,
                                                  lightCenter: lightCenter,
                                                  scale: scale, extraLights: extraLights, nearbyLights: nearbyLights,
                                                  build: build)
        drawStamp(sprite, context: &context, at: origin, scale: scale * CGFloat(sprite.stride))
    }

    private func drawStamp(_ stamp: CityStackLibrary.Stamp, context: inout GraphicsContext, at origin: CGPoint, scale: CGFloat) {
        let pitch = IsoProjection.s * scale / CitySpriteAtlas.groundTexelsPerWorldUnit
        let rect = CGRect(x: origin.x - stamp.anchor.x * pitch, y: origin.y - stamp.anchor.y * pitch,
                          width: CGFloat(stamp.image.width) * pitch, height: CGFloat(stamp.image.height) * pitch)
        context.draw(stamp.drawable, in: rect)
    }
}

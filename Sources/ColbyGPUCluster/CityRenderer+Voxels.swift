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

    typealias Stamp = CityVoxelCache.Stamp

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
        let angle, stride: Int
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
        let geometry = lighting.geometryKey
        let keyLighting = switch layer {
        case .combined: geometry
        case .opaqueCast: CityLighting.GeometryKey(shadowXQuarterUnits: geometry.shadowXQuarterUnits,
                                                  shadowYQuarterUnits: geometry.shadowYQuarterUnits,
                                                  castAlpha: 0, contactAlpha: 0)
        case .contact: CityLighting.GeometryKey(shadowXQuarterUnits: 0, shadowYQuarterUnits: 0,
                                                castAlpha: 0, contactAlpha: geometry.contactAlpha)
        }
        let id = ShadowKey(model: key, angle: angle & 15, stride: stride, elevation: elevation,
                           layer: layer, lighting: keyLighting)
        if let hit = shadows.value(for: id) { return hit }
        guard let projection = model(key, build: build).shadow(lighting: lighting, angle: angle, stride: stride,
                                                               elevation: elevation, layer: layer) else { return nil }
        let result = Stamp(image: projection.image, anchor: projection.anchor, stride: stride)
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
        if (!nearbyLights || !frame.hasSurfaceLights), extraLights.isEmpty {
            return shaded(key: key, angle: angle, stride: stride, frame: frame, modelScale: modelScale, lights: [], build: build)
        }
        let bucket = Int((frame.sample.t * 192).rounded())
        let offset = CitySpriteAtlas.heroLightOffset
        let elevation = surfaceZ + offset.worldZ
        let x = origin.x + offset.projected.x, y = origin.y + offset.projected.y
        let pivot = CGPoint(x: x, y: y - offset.worldZ * IsoProjection.fz)
        let zBucket = Int((elevation * CityScale.groundTexelsPerWorldUnit).rounded())
        let id = PlacementKey(asset: key, angle: angle, stride: stride, modelScale: modelScale, groundX: Int(x),
                              groundY: Int(y + surfaceZ * IsoProjection.fz), zBucket: zBucket, timeBucket: bucket,
                              storm: frame.storm, flash: frame.flash)
        let previous = recent.value(for: id)
        if frame.interacting, let previous { return previous }
        let center = lightCenter.map { CGPoint(x: $0.x + offset.projected.x, y: $0.y + offset.projected.y) }
        let maxExtent = CityVoxelFrame.maximumReceiverExtent
        let extent = center == nil ? min(maxExtent, 1.8 * max(1, modelScale)) : maxExtent
        var lights = nearbyLights ? frame.lights(at: pivot, surfaceZ: elevation, around: center, extent: extent) : []
        // Authored lights use unstrided, already oriented model texels. Put
        // their centers and radii in the same world units as the frame emitters.
        if modelScale == 1 {
            lights.append(contentsOf: extraLights)
        } else {
            for light in extraLights {
                lights.append(CityPixelLight(position: light.position * modelScale, color: light.color,
                                             radius: light.radius * modelScale, intensity: light.intensity,
                                             beamHeading: light.beamHeading))
            }
        }
        let stamp = shaded(key: key, angle: angle, stride: stride, frame: frame, modelScale: modelScale, lights: lights, build: build)
        if previous !== stamp {
            recent.insert(stamp, for: id, cost: stamp.image.bytesPerRow * stamp.image.height)
        }
        return stamp
    }

    private func shaded(key: String, angle: Int, stride: Int, frame: CityVoxelFrame, modelScale: Float,
                        lights: [CityPixelLight], build: () -> CityVoxelStack) -> Stamp {
        // Below native scale, crease and rim coverage already use 1×.
        // Without point lights the texels shade identically at those scales.
        let shadeScale = lights.isEmpty ? max(1, modelScale) : modelScale
        return CityVoxelCache.shared.sprite(key: key, angle: angle, sample: frame.sample, lights: lights,
                                           storm: frame.storm, flash: frame.flash, modelScale: shadeScale, stride: stride) {
            model(key, build: build).rasterize(angle: angle, stride: stride, modelScale: shadeScale)
        }
    }
}

extension CityRenderer {
    /// Cumulative voxel cache misses by cache: shaded sprites, cast shadows
    /// and per-placement stamps.
    static var voxelCacheMisses: [String: Int] { CityStackLibrary.shared.misses }

    func drawVoxelShadow(context: inout GraphicsContext, key: String, at origin: CGPoint, angle: Int = 0,
                         scale: CGFloat = 1, elevation: Int = 0, layer: CityVoxelStack.ShadowLayer = .combined,
                         minimumStride: Int = 1, build: () -> CityVoxelStack) {
        guard let lighting = shadowLighting ?? voxelFrame?.lighting,
              let shadow = CityStackLibrary.shared.shadow(key: key, angle: angle, lighting: lighting,
                                                         stride: max(minimumStride, voxelFrame?.stride(for: scale) ?? 1),
                                                         elevation: elevation,
                                                         layer: layer, build: build)
        else { return }
        shadow.draw(in: context, at: origin, scale: scale, frame: voxelFrame)
    }

    /// `lightCenter`, if supplied, is the footprint's projected ground point;
    /// `extraLights` are authored in this stack's oriented model texels.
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
        sprite.draw(in: context, at: origin, scale: scale, frame: frame)
    }
}

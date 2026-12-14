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

    private struct Receiver: Equatable {
        let revision: UInt64
        let pivot: SIMD3<Float>
        let center: SIMD2<Float>
        let extent: Float
        let localIntensity: Float
    }

    private final class Placement {
        weak var stamp: Stamp?
        var zRange: ClosedRange<Float>?
        var receiver: Receiver?
        var emission = RoomEmissionMask.empty
        var extraLights: [CityPixelLight] = []
    }

    // An alias stores the last verified inputs, not a second copy of the
    // image budget. The shaded cache is the long-lived owner of the stamp.
    private var recent = CityVoxelCache.CostCache<PlacementKey, Placement>(byteLimit: 3 << 20, countLimit: 8192)
    private static let placementCost = MemoryLayout<PlacementKey>.stride + MemoryLayout<Receiver>.stride
        + MemoryLayout<RoomEmissionMask>.stride + 64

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
                layer: CityVoxelStack.ShadowLayer, modelKey: String?, build: () -> CityVoxelStack) -> Stamp? {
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
        guard let projection = model(modelKey ?? key, build: build).shadow(lighting: lighting, angle: angle, stride: stride,
                                                                           elevation: elevation, layer: layer)
        else { return nil }
        let result = Stamp(image: projection.image, anchor: projection.anchor, stride: stride)
        shadows.insert(result, for: id, cost: result.byteCost)
        return result
    }

    /// Reuse the last settled local lighting while panning, even when a
    /// headlight crosses a bucket boundary. Room occupancy remains live.
    func sprite(key: String, angle: Int, origin: CGPoint, surfaceZ: CGFloat, frame: CityVoxelFrame,
                lightCenter: CGPoint?, scale: CGFloat, extraLights: [CityPixelLight], nearbyLights: Bool,
                emission: RoomEmissionMask, build: () -> CityVoxelStack) -> Stamp {
        let stride = frame.stride(for: scale)
        let modelScale = Float(scale)
        guard nearbyLights, frame.hasSurfaceLights else {
            let lights = modelScale == 1 ? extraLights : extraLights.map { Self.scaled($0, by: modelScale) }
            return shaded(key: key, angle: angle, stride: stride, frame: frame, modelScale: modelScale,
                          lights: lights, emission: emission, build: build)
        }
        let offset = CitySpriteAtlas.heroLightOffset
        let elevation = surfaceZ + offset.worldZ
        let x = origin.x + offset.projected.x, y = origin.y + offset.projected.y
        let pivot = CGPoint(x: x, y: y - offset.worldZ * IsoProjection.fz)
        let zBucket = Int((elevation * CityScale.groundTexelsPerWorldUnit).rounded())
        let id = PlacementKey(asset: key, angle: angle & 15, stride: stride, modelScale: modelScale, groundX: Int(x),
                              groundY: Int(y + surfaceZ * IsoProjection.fz), zBucket: zBucket,
                              timeBucket: CityVoxelCache.illuminationEpoch(frame.sample),
                              storm: frame.storm, flash: frame.flash)
        let previous = recent.value(for: id)
        let cache = CityVoxelCache.shared
        if frame.interacting, let previous, previous.emission == emission,
           let stamp = previous.stamp, cache.keepAlive(stamp) { return stamp }

        let center = lightCenter.map { CGPoint(x: $0.x + offset.projected.x, y: $0.y + offset.projected.y) }
        let maxExtent = CityVoxelFrame.maximumReceiverExtent
        let extent = center == nil ? min(maxExtent, 1.8 * max(1, modelScale)) : maxExtent
        let query = frame.lightQuery(at: pivot, surfaceZ: elevation, around: center)
        let receiver = query.map {
            Receiver(revision: $0.revision, pivot: $0.pivot, center: $0.center, extent: extent,
                     localIntensity: Float(frame.localIntensity))
        }
        if let previous, previous.receiver == receiver, previous.emission == emission,
           previous.extraLights == extraLights, let stamp = previous.stamp, cache.keepAlive(stamp) { return stamp }

        let placement = previous ?? Placement()
        var lights: [CityPixelLight] = []
        if let query {
            let zRange: ClosedRange<Float>
            if let retained = placement.zRange {
                zRange = retained
            } else {
                let height = model(key, build: build).heightRange
                let units = modelScale / Float(CityScale.groundTexelsPerWorldUnit)
                zRange = (height.lowerBound * units)...(height.upperBound * units)
                placement.zRange = zRange
            }
            lights = frame.lights(query, extent: extent, zRange: zRange)
        }
        if lights.isEmpty, modelScale == 1 {
            lights = extraLights
        } else if modelScale == 1 {
            lights.append(contentsOf: extraLights)
        } else {
            for light in extraLights { lights.append(Self.scaled(light, by: modelScale)) }
        }
        let stamp = shaded(key: key, angle: angle, stride: stride, frame: frame, modelScale: modelScale,
                           lights: lights, emission: emission, build: build)
        let extraCountChanged = placement.extraLights.count != extraLights.count
        placement.stamp = stamp
        placement.receiver = receiver
        placement.emission = emission
        placement.extraLights = extraLights
        if previous == nil || extraCountChanged {
            recent.insert(placement, for: id,
                          cost: Self.placementCost + extraLights.count * MemoryLayout<CityPixelLight>.stride)
        }
        return stamp
    }

    /// Authored lights use oriented, unstrided model texels.
    private static func scaled(_ light: CityPixelLight, by scale: Float) -> CityPixelLight {
        CityPixelLight(position: light.position * scale, color: light.color, radius: light.radius * scale,
                       intensity: light.intensity, beamHeading: light.beamHeading)
    }

    private func shaded(key: String, angle: Int, stride: Int, frame: CityVoxelFrame, modelScale: Float,
                        lights: [CityPixelLight], emission: RoomEmissionMask, build: () -> CityVoxelStack) -> Stamp {
        let creaseScale = max(1, modelScale)
        return CityVoxelCache.shared.sprite(key: key, angle: angle, sample: frame.sample, lights: lights,
                                           storm: frame.storm, flash: frame.flash, modelScale: modelScale,
                                           stride: stride, emission: emission) {
            model(key, build: build).rasterize(angle: angle, stride: stride, modelScale: creaseScale)
        }
    }
}

extension CityRenderer {
    /// Cumulative voxel cache misses by cache: shaded sprites, cast shadows
    /// and per-placement stamps.
    static var voxelCacheMisses: [String: Int] { CityStackLibrary.shared.misses }

    func drawVoxelShadow(context: inout GraphicsContext, key: String, at origin: CGPoint, angle: Int = 0,
                         scale: CGFloat = 1, elevation: Int = 0, layer: CityVoxelStack.ShadowLayer = .combined,
                         minimumStride: Int = 1, modelKey: String? = nil, visibleRect: CGRect? = nil,
                         build: () -> CityVoxelStack) {
        guard let lighting = shadowLighting ?? voxelFrame?.lighting,
              let shadow = CityStackLibrary.shared.shadow(key: key, angle: angle, lighting: lighting,
                                                         stride: max(minimumStride, voxelFrame?.stride(for: scale) ?? 1),
                                                         elevation: elevation,
                                                         layer: layer, modelKey: modelKey, build: build)
        else { return }
        shadow.draw(in: context, at: origin, scale: scale, frame: voxelFrame, visibleRect: visibleRect)
    }

    /// `lightCenter`, if supplied, is the footprint's projected ground point;
    /// `extraLights` are authored in this stack's oriented model texels.
    func drawVoxel(context: inout GraphicsContext, key: String, at origin: CGPoint, angle: Int = 0,
                   surfaceZ: CGFloat = 0, lightCenter: CGPoint? = nil, scale: CGFloat = 1,
                   extraLights: [CityPixelLight] = [], nearbyLights: Bool = true,
                   emission: RoomEmissionMask = .empty, hitSink: CitySceneHitSink? = nil,
                   hit: CitySceneEntity? = nil, locator: CityTelemetryLocator? = nil, build: () -> CityVoxelStack) {
        if shadowLighting != nil {
            drawVoxelShadow(context: &context, key: key, at: origin, angle: angle, scale: scale, build: build)
            return
        }
        guard let frame = voxelFrame else { return }
        let sprite = CityStackLibrary.shared.sprite(key: key, angle: angle, origin: origin, surfaceZ: surfaceZ, frame: frame,
                                                  lightCenter: lightCenter,
                                                  scale: scale, extraLights: extraLights, nearbyLights: nearbyLights,
                                                  emission: emission, build: build)
        sprite.draw(in: context, at: origin, scale: scale, frame: frame)
        if let hitSink, let hit {
            hitSink.record(.init(id: hit.id, layer: hit.layer, anchor: hit.anchor, sortKey: hit.sortKey,
                                 box: hit.box, screenBounds: hit.depthBounds,
                                 projectedVisualBounds: sprite.projectedBounds(at: origin, scale: scale),
                                 hitTarget: hit.hitTarget, minimumHitRadius: hit.minimumHitRadius), stamp: sprite, locator: locator)
        }
    }
}

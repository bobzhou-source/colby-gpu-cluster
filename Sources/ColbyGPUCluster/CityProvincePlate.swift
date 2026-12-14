import SwiftUI

/// The far camera cannot resolve moving leaves or fan blades. Bake stationary
/// solids once at the actual backing resolution, not at the terrain tile's
/// zoom bucket. Moving actors, weather, vehicles and sky stay on the live clock.
@MainActor
final class CityProvincePlate {
    struct Key: Equatable {
        let layout: UUID
        let observation: UUID
        let camera: CityCamera
        let size: CGSize
        let scale: CGFloat
        let sample: CityPalette.Sample
        let weather: WeatherTier
        let flash: Bool
        let still: Bool
        let interactive: Bool
        let stages: [String: Int]
        let sites: [String: SiteLifecycle]
        let telemetry: CityTelemetryDirectives
        let rooms: Set<RoomID>
        let eras: [String: CityRuntimeEra]
    }

    private static var last: CityProvincePlate?
    private let key: Key
    private let image: CGImage
    private let hits: [CitySceneEntity]
    private let occlusion: CityProvinceDepth

    private init(key: Key, image: CGImage, hits: [CitySceneEntity], occlusion: CityProvinceDepth) {
        self.key = key
        self.image = image
        self.hits = hits
        self.occlusion = occlusion
    }

    static func render(key: Key, paint: @escaping @MainActor (inout GraphicsContext, inout CityLiveQueue, CitySceneHitSink?) -> Void) -> CityProvincePlate? {
        if let last, last.key == key { return last }
        let sink = key.interactive ? CitySceneHitSink() : nil
        let depth = CityProvinceDepth()
        let view = Canvas { ctx, _ in
            var solids = CityLiveQueue()
            sink?.beginFrame(camera: key.camera)
            ctx.translateBy(x: key.camera.translation.width, y: key.camera.translation.height)
            ctx.scaleBy(x: key.camera.scale, y: key.camera.scale)
            paint(&ctx, &solids, sink)
            solids.draw(context: &ctx, hitSink: sink, recording: depth)
        }.frame(width: key.size.width, height: key.size.height).environment(\.displayScale, key.scale)
        let renderer = ImageRenderer(content: view)
        renderer.scale = key.scale
        guard let image = renderer.cgImage else { return nil }
        let plate = CityProvincePlate(key: key, image: image, hits: sink?.entities ?? [], occlusion: depth)
        last = plate
        return plate
    }

    func composite(in context: inout GraphicsContext, queue: inout CityLiveQueue, sink: CitySceneHitSink?) {
        let rect = CGRect(origin: key.camera.invert(.zero), size: CGSize(
            width: CGFloat(image.width) / (key.scale * key.camera.scale),
            height: CGFloat(image.height) / (key.scale * key.camera.scale)))
        context.draw(Image(decorative: image, scale: 1).interpolation(.none), in: rect)
        sink?.appendProjected(hits)
        queue.provinceDepth = occlusion
    }
}

/// Index the same solids and separating axes as the live Kahn pass. A moving
/// object behind a retained solid is clipped against its projected hull, not
/// its bounding rectangle (which would cut holes in the street at corners).
@MainActor
final class CityProvinceDepth {
    private struct Hull {
        let box: CityWorldBox
        let bounds: CGRect
        let path: Path
    }
    private var cells: [SIMD2<Int>: [Int]] = [:]
    private var solids: [Hull] = []
    private var seen: [Int] = []
    private var stamp = 0
    private func cell(_ value: CGFloat) -> Int { Int(floor(value / 64)) }

    func record(_ box: CityWorldBox) {
        let bounds = box.projectedBounds
        guard !bounds.isEmpty, box.maxZ > box.minZ else { return }
        let a = box.minX, b = box.maxX, c = box.minY, d = box.maxY
        let low = box.minZ, high = box.maxZ
        var path = Path()
        path.addLines([IsoProjection.project(a, c, high), IsoProjection.project(b, c, high),
                       IsoProjection.project(b, c, low), IsoProjection.project(b, d, low),
                       IsoProjection.project(a, d, low), IsoProjection.project(a, d, high)])
        path.closeSubpath()
        let index = solids.count
        solids.append(Hull(box: box, bounds: bounds, path: path))
        seen.append(0)
        for x in cell(bounds.minX)...cell(bounds.maxX) {
            for y in cell(bounds.minY)...cell(bounds.maxY) { cells[SIMD2(x, y), default: []].append(index) }
        }
    }

    func draw(_ entity: CitySceneEntity, in context: GraphicsContext, sink: CitySceneHitSink?, paint: CityLiveDraw) {
        var layer = context
        let bounds = entity.depthBounds
        var hidden = false
        if entity.layer == .world, !bounds.isEmpty, bounds.isFiniteRect {
            stamp &+= 1
            for x in cell(bounds.minX)...cell(bounds.maxX) {
                for y in cell(bounds.minY)...cell(bounds.maxY) {
                    guard let indices = cells[SIMD2(x, y)] else { continue }
                    for i in indices where seen[i] != stamp {
                        seen[i] = stamp
                        let hull = solids[i]
                        guard hull.bounds.intersects(bounds), CityWorldBox.isBehind(entity.box, hull.box) == true else { continue }
                        if hull.path.contains(CGPoint(x: bounds.midX, y: bounds.midY)) { hidden = true }
                        layer.clip(to: hull.path, options: .inverse)
                    }
                }
            }
        }
        if !hidden { sink?.record(entity) }
        paint(&layer)
    }
}

private extension CGRect {
    var isFiniteRect: Bool { !isInfinite && minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite }
}

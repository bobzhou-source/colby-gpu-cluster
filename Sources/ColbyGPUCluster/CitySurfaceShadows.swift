import SwiftUI

/// Shadow commands have receivers, not depth keys. The street is painted
/// before the world; each raised receiver consumes its commands immediately
/// after painting its top, before any of its occupants can be drawn.
@MainActor
final class CitySurfaceShadows {
    private var ground: [CityLiveDraw] = []
    private var receivers: [String: [CityLiveDraw]] = [:]
    var rising: [String: [BuildingSpec]] = [:]

    func isRising(_ building: BuildingSpec, on plot: CityPlot) -> Bool {
        rising[plot.id]?.contains(building) == true
    }

    nonisolated init() {}

    func add(on id: String? = nil, _ draw: @escaping CityLiveDraw) {
        if let id { receivers[id, default: []].append(draw) }
        else { ground.append(draw) }
    }

    func drawGround(in context: inout GraphicsContext) {
        for draw in ground { draw(&context) }
    }

    func drawPodium(_ plot: CityPlot, in context: inout GraphicsContext) {
        drawSurface(plot.id, in: &context)
    }

    func drawSurface(_ id: String, in context: inout GraphicsContext) {
        guard let commands = receivers[id] else { return }
        for draw in commands { draw(&context) }
    }
}

extension CityRenderer {
    /// Only the model and pose selection is shared between passes. Neither
    /// the depth queue nor the shaded sprite cache emits any ground ink.
    func shadowPainter(_ lighting: CityLighting.Sample) -> Self {
        var renderer = self
        renderer.shadowLighting = lighting
        return renderer
    }

    func receiver(x: CGFloat, y: CGFloat, z: CGFloat, plan: CityRenderPlan) -> String? {
        guard z >= CityScale.plotSlabHeight else { return nil }
        return plan.visiblePlots.first {
            !$0.isCivic && x >= $0.x && x < $0.x + $0.w && y >= $0.y && y < $0.y + $0.d
        }?.id
    }

    static func surfacePath(x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, z: CGFloat) -> Path {
        var path = Path()
        path.move(to: IsoProjection.project(x, y, z))
        path.addLine(to: IsoProjection.project(x + w, y, z))
        path.addLine(to: IsoProjection.project(x + w, y + d, z))
        path.addLine(to: IsoProjection.project(x, y + d, z))
        path.closeSubpath()
        return path
    }

    func groundReceiver(_ context: GraphicsContext, chasm: CGRect?) -> GraphicsContext {
        var canvas = context
        canvas.clip(to: staticPaths.ground)
        if let chasm {
            canvas.clip(to: Self.surfacePath(x: chasm.minX, y: chasm.minY, w: chasm.width, d: chasm.height, z: 0),
                        options: .inverse)
        }
        return canvas
    }

    /// A lower receiver sees the same parallel cast translated along the
    /// ray. Use the voxel raster's quantized direction so both stamps align.
    nonisolated static func pavementCastAnchor(_ origin: CGPoint, height: CGFloat,
                                               geometry: CityLighting.GeometryKey) -> CGPoint {
        let dx = CGFloat(geometry.shadowXQuarterUnits) * height / 40
        let dy = CGFloat(geometry.shadowYQuarterUnits) * height / 40
        return CGPoint(x: origin.x + (dx - dy) * IsoProjection.s,
                       y: origin.y + (dx + dy) * IsoProjection.fy)
    }

    static let shadowInk = Color(red: 16 / 255, green: 17 / 255, blue: 38 / 255)

    /// Accumulate rounded silhouettes on a single receiver. A grove needs
    /// two fills, and overlapping branches cast one shadow, not a dark seam.
    @MainActor struct RoundedShadows {
        private var cast = Path()
        private var contact = Path()

        mutating func addTree(_ tree: Tree, z: CGFloat = 0, lighting: CityLighting.Sample) {
            let canopy = 0.65 + tree.size * 0.6
            add(at: IsoProjection.project(tree.x, tree.y, z), radius: canopy * 0.48,
                height: 1.2 + canopy, lighting: lighting)
        }
        mutating func add(at foot: CGPoint, radius: CGFloat, height: CGFloat, lighting: CityLighting.Sample,
                          jump: CGFloat = 0) {
            let r = radius * IsoProjection.s
            let squash = IsoProjection.fy / IsoProjection.s
            let delta = lighting.displacement(height: height)
            let dx = (delta.width - delta.height) * IsoProjection.s
            let dy = (delta.width + delta.height) * IsoProjection.s
            let length = hypot(dx, dy)
            if length > 0 {
                let x = dx / length, y = dy / length
                let center = 0.5 + jump / height
                let axis = CGAffineTransform(a: x, b: y * squash, c: -y, d: x * squash,
                                             tx: foot.x + dx * center, ty: foot.y + dy * center * squash)
                let half = length * 0.5 + r * 0.8
                cast.addEllipse(in: CGRect(x: -half, y: -r, width: half * 2, height: r * 2), transform: axis)
            }
            let size = r * (1 - 0.4 * min(jump / 0.75, 1))
            contact.addEllipse(in: CGRect(x: foot.x - size, y: foot.y - size * squash,
                                          width: size * 2, height: size * 2 * squash))
        }

        func draw(in context: inout GraphicsContext, lighting: CityLighting.Sample,
                  opacity: Double = 1, jump: CGFloat = 0) {
            context.fill(cast, with: .color(shadowInk.opacity(lighting.shadowOpacity * opacity)))
            let weight = max(0, 1 - jump / 0.75)
            context.fill(contact, with: .color(shadowInk.opacity(lighting.contactOpacity * weight * opacity)))
        }
    }

    static func roundShadow(in context: inout GraphicsContext, at foot: CGPoint, radius: CGFloat,
                            height: CGFloat, lighting: CityLighting.Sample, jump: CGFloat = 0,
                            opacity: Double = 1) {
        var shape = RoundedShadows()
        shape.add(at: foot, radius: radius, height: height, lighting: lighting, jump: jump)
        shape.draw(in: &context, lighting: lighting, opacity: opacity, jump: jump)
    }

    static func boxShadow(in context: inout GraphicsContext, footprint: CGRect, height: CGFloat,
                          z: CGFloat = 0, lighting: CityLighting.Sample) {
        boxCast(in: &context, footprint: footprint, height: height, z: z, lighting: lighting)
        let base = footprint.insetBy(dx: -0.09, dy: -0.09)
        context.fill(surfacePath(x: base.minX, y: base.minY, w: base.width, d: base.height, z: z),
                     with: .color(shadowInk.opacity(lighting.contactOpacity)))
    }

    static func boxCast(in context: inout GraphicsContext, footprint: CGRect, height: CGFloat, z: CGFloat,
                        lighting: CityLighting.Sample) {
        guard let hull = realtimeShadowQuad(x: footprint.minX, y: footprint.minY, bw: footprint.width,
                                           bd: footprint.height, h: height, lighting: lighting, z: z) else { return }
        var path = Path()
        path.addLines(hull)
        path.closeSubpath()
        context.fill(path, with: .color(shadowInk.opacity(lighting.shadowOpacity)))
    }
}

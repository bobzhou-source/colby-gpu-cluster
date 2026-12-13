import CoreGraphics

/// One campground's equipment in world space. The voxel stamps, the canvas
/// fallback, and the nav graph all read this layout, so seats and footpaths
/// avoid exactly the tents, logs and hearth the renderer paints.
extension CitySceneStaticPaths.Campground {
    /// A camp's heading snapped to the 16 voxel stamp angles.
    var headingStep: Int { Self.headingStep(heading) }
    var quantizedHeading: CGFloat { CityVoxelStack.heading(angleStep: headingStep) }

    static func headingStep(_ heading: CGFloat) -> Int {
        CityVoxelStack.angleStep(heading: heading)
    }

    /// Rotates a camp-local offset by the quantized heading.
    func world(_ local: CGPoint) -> CGPoint {
        let angle = quantizedHeading
        let c = cos(angle), s = sin(angle)
        return CGPoint(x: center.x + local.x * c - local.y * s, y: center.y + local.x * s + local.y * c)
    }

    /// World-space ground rect around a camp-local rectangle (rotated AABB).
    func worldRect(_ part: CityCampgroundLayout.Part) -> CGRect {
        let mid = world(part.center)
        let angle = quantizedHeading
        let c = abs(cos(angle)), s = abs(sin(angle))
        let halfX = c * part.half.width + s * part.half.height
        let halfY = s * part.half.width + c * part.half.height
        return CGRect(x: mid.x - halfX, y: mid.y - halfY, width: halfX * 2, height: halfY * 2)
    }

    /// Every piece of equipment that can stand in this camp, regardless of
    /// the live tent count, so the static graph never routes through one.
    /// Tents carry their guy-rope stakes as padding. `CitySceneStaticPaths`
    /// registers each rect once in `CityOccupancy` as `.campground`.
    var obstacles: [CGRect] {
        let pad = CityCampgroundLayout.guyRopePadding
        return CityCampgroundLayout.tents.map { worldRect($0).insetBy(dx: -pad, dy: -pad) }
            + ([CityCampgroundLayout.hearth] + CityCampgroundLayout.tents.map(\.backpack)
                + CityCampgroundLayout.benches + [CityCampgroundLayout.thermos, CityCampgroundLayout.bedroll])
            .map(worldRect)
    }
}

/// Camp-local layout in world units. Voxel parts are authored at 18 texels
/// per unit (the city ruler divided by the camp stamp scale).
enum CityCampgroundLayout {
    struct Part: Sendable {
        let center: CGPoint
        let half: CGSize
        let height: CGFloat

        /// The pack leaning against a tent's +x/+y corner.
        var backpack: Part {
            Part(center: CGPoint(x: center.x + 22 / CityCampgroundLayout.texelsPerUnit, y: center.y + 15.5 / CityCampgroundLayout.texelsPerUnit),
                 half: CGSize(width: 3 / CityCampgroundLayout.texelsPerUnit, height: 2.5 / CityCampgroundLayout.texelsPerUnit),
                 height: 8 / CityCampgroundLayout.texelsPerUnit)
        }
    }

    static let texelsPerUnit = CityScale.groundTexelsPerWorldUnit / CityScale.campgroundScale
    /// Guy ropes and stakes reach this far past a tent's fly.
    static let guyRopePadding: CGFloat = 0.25

    private static func part(_ pivot: (Int, Int), extent: CityScale.Extent, raisedBy: CGFloat = 0) -> Part {
        Part(center: CGPoint(x: CGFloat(pivot.0) / texelsPerUnit, y: CGFloat(pivot.1) / texelsPerUnit),
             half: CGSize(width: extent.length / 2, height: extent.width / 2), height: extent.height + raisedBy)
    }

    static let hearth = part((0, 0), extent: CityScale.Prop.campfire)
    static let tents = CityVoxelProps.campTentSites.map { part($0, extent: CityScale.Prop.campTent) }
    /// Two log benches; the near one carries a three-model-texel mug.
    static let benches = CityVoxelProps.campBenchPivots.enumerated().map {
        part($0.element, extent: CityScale.Prop.campLogBench, raisedBy: $0.offset == 1 ? 3 / texelsPerUnit : 0)
    }
    static let thermos = part(CityVoxelProps.campThermosPivot, extent: CityScale.Prop.campThermos)
    /// Shown instead of tents when nobody is camping.
    static let bedroll = Part(center: CGPoint(x: 22 / texelsPerUnit, y: 10.5 / texelsPerUnit),
                              half: CGSize(width: 7 / texelsPerUnit, height: 5.5 / texelsPerUnit), height: 0.25)
}

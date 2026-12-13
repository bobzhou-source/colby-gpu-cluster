import SwiftUI

/// The river runs in a channel cut below the meadow. The bank line
/// (`staticPaths.river`) is the opening at z = 0; the exposed far wall shows
/// a turf lip, ochre clay and wet slate down to the water surface.
enum CityWaterline {
    /// World z of the water surface. Everything that floats sits here.
    static let surfaceZ: CGFloat = -0.55
    /// Bottom of the turf lip on the exposed bank wall.
    static let turfZ: CGFloat = -0.12
    /// Bottom of the ochre clay stratum; wet slate continues to the water.
    static let clayZ: CGFloat = -0.36
    /// Screen distance the water surface drops below the bank line.
    static var screenDrop: CGFloat { -surfaceZ * IsoProjection.fz }
}

extension CityRenderer {
    /// Screen region where an object floating on the water, up to `height`
    /// world units above the surface, is not hidden by the camera-side bank:
    /// the river opening swept upward by the object's projected height.
    /// Clip to it before painting anything that sits on the water.
    func waterlineVisibleRegion(height: CGFloat) -> Path {
        let rise = (height - CityWaterline.surfaceZ) * IsoProjection.fz
        let steps = max(1, Int((rise / 1.5).rounded(.up)))
        var region = Path()
        for step in 0...steps {
            region.addPath(staticPaths.river.offsetBy(dx: 0, dy: -rise * CGFloat(step) / CGFloat(steps)))
        }
        return region
    }
}

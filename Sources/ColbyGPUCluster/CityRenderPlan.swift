import CoreGraphics

@MainActor
struct CityRenderPlan {
    /// The projected rect the canvas shows.
    let viewport: CGRect
    /// The culling rect: `viewport`, or everything when culling is off.
    let visibleRect: CGRect
    /// Plots drawn this frame: their bodies reach the culling rect. The
    /// separate pavement shadow pass includes offscreen casters as needed.
    let visiblePlots: [CityPlot]
    /// Plots whose building lights may reach a receiver in the culling rect;
    /// a superset of `visiblePlots`, used only to gather lights.
    let lightPlots: [CityPlot]
    /// Plots whose bodies show in the viewport. Name labels are screen
    /// furniture laid out among these, independent of culling margins.
    let onscreenPlots: [CityPlot]
    let visibleForest: [Tree]
    let visibleProps: [CityPlacementPlan.Prop]
    let visibleParkedCars: [CityPlacementPlan.ParkedCar]
    /// Supersets of the above whose cast sun shadows reach the culling rect.
    /// Only their ground shadows paint; bodies come from the visible lists.
    let shadowForest: [Tree]
    let shadowProps: [CityPlacementPlan.Prop]
    let shadowParkedCars: [CityPlacementPlan.ParkedCar]
    let band: ZoomBand
    let lifeScale: CityRenderer.LifeScale

    init(
        scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        camera: CityCamera,
        size: CGSize,
        band: ZoomBand,
        allocationFraction: Double = 0
    ) {
        let viewport = CGRect(
            x: -camera.translation.width / camera.scale,
            y: -camera.translation.height / camera.scale,
            width: size.width / camera.scale,
            height: size.height / camera.scale
        )
        let visibleRect = CityRenderPolicies.viewportCulling ? viewport : CGRect(x: -1e7, y: -1e7, width: 2e7, height: 2e7)

        self.viewport = viewport
        self.visibleRect = visibleRect
        self.visiblePlots = scape.sortedPlots.filter {
            staticPaths.renderBoundsByPlotID[$0.id, default: .null].intersects(visibleRect)
        }
        self.lightPlots = scape.sortedPlots.filter {
            staticPaths.lightBoundsByPlotID[$0.id, default: .null].intersects(visibleRect)
        }
        self.onscreenPlots = scape.sortedPlots.filter {
            staticPaths.renderBoundsByPlotID[$0.id, default: .null].intersects(viewport)
        }
        self.visibleForest = staticPaths.forestIndices(intersecting: visibleRect).map { staticPaths.forest[$0] }
        self.visibleProps = staticPaths.propIndices(intersecting: visibleRect).map { staticPaths.placement.props[$0] }
        let fill = CityParkingGeometry.civilianFill(allocationFraction: allocationFraction)
        let placement = staticPaths.placement
        func filledCars(_ indices: [Int]) -> [CityPlacementPlan.ParkedCar] {
            indices.compactMap { placement.showsParkedCar(at: $0, fill: fill) ? placement.parkedCars[$0] : nil }
        }
        self.visibleParkedCars = band == .province ? [] : filledCars(staticPaths.parkedCarIndices(intersecting: visibleRect))
        self.shadowForest = staticPaths.forestShadowIndices(intersecting: visibleRect).map { staticPaths.forest[$0] }
        self.shadowProps = staticPaths.propShadowIndices(intersecting: visibleRect).map { staticPaths.placement.props[$0] }
        self.shadowParkedCars = band == .province ? [] : filledCars(staticPaths.parkedCarShadowIndices(intersecting: visibleRect))
        self.band = band
        self.lifeScale = CityRenderer.lifeScale(in: band)
    }
}

// MARK: - Detail thresholds


struct CityDetailLevel: Equatable, Sendable {
    static let streetDetail: ClosedRange<CGFloat> = 1.2...1.6
    /// Actors fade in from mid city zoom so the data-driven life (workers,
    /// shoppers) is visible well before street level.
    static let actors: ClosedRange<CGFloat> = 1.15...1.6

    let scale: CGFloat
    let band: ZoomBand

    func fade(_ range: ClosedRange<CGFloat>) -> Double {
        guard range.upperBound > range.lowerBound else {
            return scale >= range.upperBound ? 1 : 0
        }
        guard scale > range.lowerBound else { return 0 }
        guard scale < range.upperBound else { return 1 }

        let t = Double((scale - range.lowerBound) / (range.upperBound - range.lowerBound))
        return t * t * (3 - 2 * t)
    }
}

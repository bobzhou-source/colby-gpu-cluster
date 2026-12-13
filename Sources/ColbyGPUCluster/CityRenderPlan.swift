import CoreGraphics

@MainActor
struct CityRenderPlan {
    let visibleRect: CGRect
    let visiblePlots: [CityPlot]
    let visibleForest: [Tree]
    let visibleProps: [CityPlacementPlan.Prop]
    let visibleParkedCars: [CityPlacementPlan.ParkedCar]
    let band: ZoomBand
    let lifeScale: CityRenderer.LifeScale

    init(
        scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        camera: CityCamera,
        size: CGSize,
        band: ZoomBand
    ) {
        let visibleRect = CGRect(
            x: -camera.translation.width / camera.scale,
            y: -camera.translation.height / camera.scale,
            width: size.width / camera.scale,
            height: size.height / camera.scale
        )

        self.visibleRect = visibleRect
        self.visiblePlots = scape.sortedPlots.filter {
            staticPaths.renderBoundsByPlotID[$0.id, default: .null].intersects(visibleRect)
        }
        self.visibleForest = staticPaths.forestIndices(intersecting: visibleRect).map { staticPaths.forest[$0] }
        self.visibleProps = staticPaths.propIndices(intersecting: visibleRect).map { staticPaths.placement.props[$0] }
        self.visibleParkedCars = band == .province ? [] : staticPaths.parkedCarIndices(intersecting: visibleRect)
            .map { staticPaths.placement.parkedCars[$0] }
        self.band = band
        self.lifeScale = CityRenderer.lifeScale(in: band)
    }
}

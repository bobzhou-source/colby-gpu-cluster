import AppKit
import SwiftUI

extension CityRenderer {
    enum WorldDepthKind: Equatable {
        case forestTree
        case plotSlab
        case building
        case plotTree
        case civicPlot
        case lamp
        case prop
        case parkedCar
        case titan
    }

    /// Every stationary vertical object of the world. Each one becomes a
    /// box in the per-frame `CityDepthScene`, interleaved with the live
    /// actors, vehicles and landmarks.
    enum WorldDepthItem {
        case forestTree(Tree)
        case plotSlab(CityPlot)
        case building(CityPlot, BuildingSpec)
        case plotTree(CityPlot, Tree, lollipop: Bool, z: CGFloat)
        case civicPlot(CityPlot)
        case lamp(CGPoint)
        case prop(CityPlacementPlan.Prop)
        case parkedCar(CityPlacementPlan.ParkedCar)
        case titan(CityIsometricTitanGeometry, CityTitanSolid)

        var kind: WorldDepthKind {
            switch self {
            case .forestTree: .forestTree
            case .plotSlab: .plotSlab
            case .building: .building
            case .plotTree: .plotTree
            case .civicPlot: .civicPlot
            case .lamp: .lamp
            case .prop: .prop
            case .parkedCar: .parkedCar
            case .titan: .titan
            }
        }
    }

    struct WorldDepthEntry {
        let box: CityWorldBox
        let screenBounds: CGRect?
        let priority: CGFloat
        let item: WorldDepthItem
    }

    nonisolated static func farTrafficDescriptor(
        for car: CityVehicle
    ) -> CitySceneEntity {
        guard case .ambient = car.kind else { preconditionFailure("Expected ambient traffic") }
        // Ambient positions already carry their lane offset.
        let x = car.x, y = car.y
        return CitySceneEntity(
            id: car.id,
            layer: .world,
            anchor: CityWorldAnchor(x: x, y: y, z: 0.15),
            sortKey: IsoProjection.sortKey(x: x, y: y),
            box: .around(x: x, y: y, radius: 0.3, z0: 0.15, z1: 0.6),
            screenBounds: nil
        )
    }

    func voxelTrafficDescriptor(_ car: CityVehicle) -> CitySceneEntity {
        let center = car.voxelCenter
        return CitySceneEntity(
            id: car.id, anchor: CityWorldAnchor(x: center.x, y: center.y, z: 0),
            sortKey: center.x + center.y, box: vehicleDepthBox(car),
            screenBounds: vehicleVisualBounds(car)
        )
    }

    func renderBounds(for plot: CityPlot) -> CGRect {
        let maximumHeight = max(10, plot.buildings.map { $0.h * constructionGrowScaleMaximum }.max() ?? 0)
        return projectedBounds(for: [
            IsoProjection.project(plot.x, plot.y),
            IsoProjection.project(plot.x + plot.w, plot.y),
            IsoProjection.project(plot.x, plot.y + plot.d),
            IsoProjection.project(plot.x + plot.w, plot.y + plot.d),
            IsoProjection.project(plot.x, plot.y, maximumHeight),
            IsoProjection.project(plot.x + plot.w, plot.y, maximumHeight),
            IsoProjection.project(plot.x, plot.y + plot.d, maximumHeight),
            IsoProjection.project(plot.x + plot.w, plot.y + plot.d, maximumHeight),
        ])
    }

    /// Footprint radius of a tree trunk in the depth scene: narrow, so a
    /// tree beside a wall never reads as interpenetrating it, while the
    /// screen bounds below stay canopy-sized for overlap detection.
    nonisolated static let treeTrunkDepthRadius: CGFloat = 0.35

    nonisolated static func treeDepthBox(x: CGFloat, y: CGFloat, size: CGFloat, baseZ: CGFloat) -> (box: CityWorldBox, screen: CGRect) {
        let canopy = 0.65 + size * 0.6
        let height = 1.2 + canopy * 1.6
        let box = CityWorldBox.around(x: x, y: y, radius: treeTrunkDepthRadius, z0: baseZ, z1: baseZ + height)
        let screen = CityWorldBox.around(x: x, y: y, radius: canopy * 1.1, z0: baseZ, z1: baseZ + height + canopy)
            .projectedBounds
        return (box, screen)
    }

    /// Depth entries for every stationary vertical object. Plot podiums are
    /// 0.7wu slabs; their buildings and trees stand on top (z >= 0.7), so
    /// the slab always paints first and anything north of it paints behind.
    nonisolated static func worldDepthEntries(
        plots: [CityPlot],
        forest: [Tree],
        lamps: [CGPoint],
        props: [CityPlacementPlan.Prop] = [],
        parkedCars: [CityPlacementPlan.ParkedCar] = [],
        voxel: Bool = false,
        titan: CityIsometricTitanGeometry? = nil,
        titanSolids: [CityTitanSolid] = [],
        pavilions: (CityPlot) -> [BuildingSpec] = { $0.buildings },
        plotTrees: (CityPlot) -> [Tree] = { $0.trees },
        civicFloatZ: (CityPlot) -> CGFloat? = { _ in nil }
    ) -> [WorldDepthEntry] {
        var entries: [WorldDepthEntry] = []
        entries.reserveCapacity(plots.count * 6 + forest.count + lamps.count + props.count + parkedCars.count + titanSolids.count)
        for plot in plots {
            if plot.isCivic {
                let floatZ = civicFloatZ(plot)
                let z0: CGFloat = floatZ.map {
                    voxel ? $0 + CivicArchetype.slabHeight - CityVoxelProps.islandDepth(for: plot) : $0 - 3.5
                } ?? 0
                let z1: CGFloat = (floatZ ?? 0) + 14
                let box = CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z0: z0, z1: z1)
                entries.append(WorldDepthEntry(
                    box: box,
                    screenBounds: box.projectedBounds.insetBy(dx: -18, dy: -14),
                    priority: plot.x + plot.y,
                    item: .civicPlot(plot)
                ))
                continue
            }
            entries.append(WorldDepthEntry(
                box: CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z0: 0, z1: 0.7),
                screenBounds: nil,
                priority: plot.x + plot.y,
                item: .plotSlab(plot)
            ))
            for building in pavilions(plot) {
                let height = min(building.h, maxBuildingWorldHeight)
                let envelope = voxel ? CityVoxelBuildings.worldBounds(plot: plot, building: building) : nil
                let box = CityWorldBox(
                    x: plot.x + building.ox,
                    y: plot.y + building.oy,
                    w: building.bw,
                    d: building.bd,
                    z0: 0.7,
                    z1: envelope?.maxZ ?? (0.7 + height + 1.4)
                )
                entries.append(WorldDepthEntry(
                    box: box,
                    // Pixel-art roofs and gables overhang the extruded box.
                    screenBounds: envelope?.projectedBounds ?? box.projectedBounds.insetBy(dx: -4, dy: -8),
                    priority: box.centroidKey,
                    item: .building(plot, building)
                ))
            }
            for tree in plotTrees(plot) {
                let geometry = treeDepthBox(x: tree.x, y: tree.y, size: tree.size, baseZ: 0.7)
                entries.append(WorldDepthEntry(
                    box: geometry.box,
                    screenBounds: geometry.screen,
                    priority: geometry.box.centroidKey,
                    item: .plotTree(plot, tree, lollipop: false, z: 0.7)
                ))
            }
        }
        for tree in forest {
            let geometry = treeDepthBox(x: tree.x, y: tree.y, size: tree.size, baseZ: 0)
            entries.append(WorldDepthEntry(
                box: geometry.box,
                screenBounds: geometry.screen,
                priority: geometry.box.centroidKey,
                item: .forestTree(tree)
            ))
        }
        for lamp in lamps {
            let box = CityWorldBox.around(x: lamp.x, y: lamp.y, radius: 0.15, z0: 0, z1: 3.2)
            entries.append(WorldDepthEntry(
                box: box,
                screenBounds: box.projectedBounds.insetBy(dx: -4, dy: -4),
                priority: box.centroidKey,
                item: .lamp(lamp)
            ))
        }
        for prop in props {
            let box = prop.worldBox
            entries.append(WorldDepthEntry(
                box: box,
                screenBounds: box.projectedBounds.insetBy(dx: -3, dy: -3),
                priority: box.centroidKey,
                item: .prop(prop)
            ))
        }
        for car in parkedCars {
            let footprint = CityPlacementResolver.curbCarFootprint(x: car.x, y: car.y)
            let box = voxel ? CityVoxelVehicles.depthBox(for: car)
                : CityWorldBox(x: footprint.minX, y: footprint.minY, w: footprint.width, d: footprint.height,
                               z0: car.surfaceZ, z1: car.surfaceZ + 0.9)
            entries.append(WorldDepthEntry(
                box: box,
                screenBounds: box.projectedBounds.insetBy(dx: -3, dy: -3),
                priority: box.centroidKey,
                item: .parkedCar(car)
            ))
        }
        if let titan {
            for solid in titanSolids {
                entries.append(WorldDepthEntry(
                    box: titanDepthBox(solid),
                    screenBounds: solid.facets.flatMap(\.projectedPoints).reduce(CGRect.null) {
                        $0.union(CGRect(origin: $1, size: .zero))
                    },
                    priority: solid.sortKey,
                    item: .titan(titan, solid)
                ))
            }
        }
        return entries
    }

    /// A thin slab just past the sky island's +x face, so waterfalls,
    /// runes and fans hanging off the island's front always paint after it.
    nonisolated static func islandFrontBox(plot: CityPlot, floatZ: CGFloat) -> CityWorldBox {
        CityWorldBox(x: plot.x + plot.w, y: plot.y, w: 0.4, d: plot.d, z0: floatZ - 3.5, z1: floatZ + 1)
    }

    nonisolated static func titanDepthBox(_ solid: CityTitanSolid) -> CityWorldBox {
        let bounds = solid.worldBounds
        return CityWorldBox(
            x: bounds.minX,
            y: bounds.minY,
            w: bounds.width,
            d: bounds.height,
            z0: solid.baseZ,
            z1: solid.baseZ + solid.height + solid.domePeak
        )
    }

    /// Paint order of the stationary world alone (tests and diagnostics).
    nonisolated static func worldDepthPaintOrder(_ entries: [WorldDepthEntry]) -> [WorldDepthItem] {
        var scene = CityDepthScene<WorldDepthItem>(reservingCapacity: entries.count)
        for entry in entries {
            scene.add(box: entry.box, screenBounds: entry.screenBounds, priority: entry.priority, payload: entry.item)
        }
        return scene.paintOrder().map { scene.items[$0].payload }
    }

    /// Culls the stationary world to the viewport and adds it to the
    /// frame's depth scene alongside the live items.
    func enqueueStaticWorld(
        queue: inout CityLiveQueue,
        ground: inout GraphicsContext,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        chasm: CGRect?,
        wind: TreeWind,
        cpuLoadByPlotID: [String: Double],
        golemPose: CityIsometricTitanGeometry,
        hitSink: CitySceneHitSink?
    ) {
        let forest = (plan.visibleForest + Self.riverIslandTrees).filter { tree in
            if let chasm, chasm.insetBy(dx: -1.5, dy: -1.5).contains(CGPoint(x: tree.x, y: tree.y)) {
                return false
            }
            return CitySceneStaticPaths.forestTreeProjectedBounds(tree).intersects(plan.visibleRect)
        }
        let caster = shadowPainter(lighting)
        if voxelFrame != nil {
            for tree in forest { drawVoxelTreeShadow(context: &ground, tree: tree, lollipop: false, z: 0) }
        } else if !forest.isEmpty {
            var grove = RoundedShadows()
            for tree in forest { grove.addTree(tree, lighting: lighting) }
            grove.draw(in: &ground, lighting: lighting)
        }
        var lamps: [CGPoint] = []
        if band != .province {
            let cullRect = plan.visibleRect.insetBy(dx: -4, dy: -4)
            lamps = scape.lamps.compactMap { lamp in
                if isCivicRoadPoint(lamp, chasm: chasm) { return nil }
                let point = CGPoint(x: lamp.0, y: lamp.1)
                return cullRect.contains(IsoProjection.project(point.x, point.y, 0)) ? point : nil
            }
        }
        var props: [CityPlacementPlan.Prop] = []
        if band == .street {
            props = plan.visibleProps.filter { prop in
                if isCivicRoadPoint((prop.x, prop.y), chasm: chasm) { return false }
                return CitySceneStaticPaths.propProjectedBounds(prop).intersects(plan.visibleRect)
            }
        }
        let civicPlotIDs: Set<String> = chasm != nil
            ? Set(scape.plots.filter(\.isCivic).map(\.id))
            : []
        let parkedCars = band == .street
            ? plan.visibleParkedCars.filter { car in
                guard case let .curb(plotID, _) = car.kind else { return false }
                if civicPlotIDs.contains(plotID) || isCivicRoadPoint((car.x, car.y), chasm: chasm) {
                    return false
                }
                return CitySceneStaticPaths.parkedCarProjectedBounds(car).intersects(plan.visibleRect)
            }
            : []
        let shadows = queue.shadows
        for lamp in lamps {
            caster.drawStreetLampFixture(context: &ground, point: lamp, sample: sample, lighting: lighting,
                                         multiplier: band == .street ? 1 : 0.7)
        }
        for car in parkedCars {
            guard case let .curb(plotID, _) = car.kind else { continue }
            shadows.add(on: plotID) { ctx in caster.drawVehicle(context: &ctx, car: car, sample: sample) }
        }
        for prop in props {
            if let id = receiver(x: prop.x, y: prop.y, z: prop.z, plan: plan) {
                shadows.add(on: id) { ctx in caster.drawStreetProp(context: &ctx, prop: prop, sample: sample) }
            } else {
                caster.drawStreetProp(context: &ground, prop: prop, sample: sample)
            }
        }
        let time = wind.date.timeIntervalSinceReferenceDate
        let titanVisible = voxelFrame == nil && !hasTitanSprite && plan.visibleRect.intersects(golemPose.renderBounds)
        let titanSolids = titanVisible
            ? (golemPose.groundedSolids + golemPose.dynamicSolids).filter { $0 != golemPose.neck && $0 != golemPose.head }
            : []
        let entries = Self.worldDepthEntries(
            plots: plan.visiblePlots,
            forest: forest,
            lamps: lamps,
            props: props,
            parkedCars: parkedCars,
            voxel: renderStyle == .voxel,
            titan: titanVisible ? golemPose : nil,
            titanSolids: titanSolids,
            pavilions: { visiblePavilions(for: $0) },
            plotTrees: { plot in
                let stage = densityStage(for: plot)
                return plot.trees.filter { CityDensity.isRevealed($0.revealStage, at: stage) }
            },
            civicFloatZ: { plot in
                civicIslandSpriteKey(for: plot) != nil ? liveCivicIslandFloatZ(for: plot, time: time) : nil
            }
        )
        for entry in entries {
            let item = entry.item
            let cpuLoad: Double
            if case let .civicPlot(plot) = item { cpuLoad = cpuLoadByPlotID[plot.id] ?? 0 } else { cpuLoad = 0 }
            let entity = hitSink == nil
                ? CitySceneEntity(sortKey: entry.priority, box: entry.box, screenBounds: entry.screenBounds)
                : worldEntity(entry, band: band)
            queue.enqueue(entity) { [self] ctx in
                drawWorldDepthItem(item, context: &ctx, shadows: shadows, sample: sample, lighting: lighting, band: band,
                                   wind: wind, cpuLoad: cpuLoad, hitSink: hitSink)
            }
        }
    }

    private func worldEntity(_ entry: WorldDepthEntry, band: ZoomBand) -> CitySceneEntity {
        var target: CityHitTarget?
        var bounds: CGRect?
        var solid = false
        switch entry.item {
        case let .plotSlab(plot):
            target = .plot(plot.id)
            solid = true
        case let .building(plot, building):
            bounds = buildingVisualBounds(plot: plot, building: building)
            target = bounds.map { _ in .plot(plot.id) }
        case let .forestTree(tree):
            let body = treeVisualBounds(tree, band: band)
            bounds = body
            target = treeHitTarget(tree, bounds: body)
        case let .plotTree(_, tree, lollipop, z):
            let body = treeVisualBounds(tree, band: band, lollipop: lollipop).offsetBy(dx: 0, dy: -z * IsoProjection.fz)
            bounds = body
            target = treeHitTarget(tree, bounds: body, lollipop: lollipop)
        case let .parkedCar(car):
            if case .curb = car.kind {
                bounds = vehicleVisualBounds(car)
                target = .parkedCar(Self.parkedCarID(car))
            }
        case .titan:
            target = .titan
        default:
            break // The civic composite records its subparts as they paint.
        }
        return CitySceneEntity(
            sortKey: entry.priority, box: entry.box, screenBounds: entry.screenBounds,
            projectedVisualBounds: bounds, hitTarget: target, hitsProjectedBox: solid
        )
    }

    private func buildingVisualBounds(plot: CityPlot, building: BuildingSpec) -> CGRect? {
        if renderStyle == .voxel { return voxelBuildingVisualBounds(plot: plot, building: building) }
        let tiers = max(1, building.tiers.count)
        let visible = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tiers, stage: densityStage(for: plot))
        let complete = visible >= tiers
        let x = plot.x + building.ox, y = plot.y + building.oy
        let anchor = IsoProjection.project(x + building.bw / 2, y + building.bd / 2)
        if complete, let key = buildingSpriteKey(for: plot, buildingIndex: plot.buildings.firstIndex(of: building) ?? 0),
           let entry = spriteAtlas.entry(forKey: key) {
            let scale = entry.footprintWidth.map { $0 > 0 ? (building.bw + building.bd) / CGFloat($0) : 1 } ?? 1
            if let rect = spriteAtlas.projectedSpriteBounds(key: key, at: anchor, scaleMultiplier: scale) { return rect }
        } else if !complete {
            if spriteAtlas.hasSprite(key: "prop.hoist.anim") { return nil } // Separate live depth item.
            let scale = max(0.35, (building.bw + building.bd) / 10)
            if let rect = spriteAtlas.projectedSpriteBounds(key: "prop.hoist", at: anchor, scaleMultiplier: scale) { return rect }
        }
        let fraction = !complete && building.tiers.indices.contains(visible - 1) ? building.tiers[visible - 1].f1 : 1
        let crown = complete ? Self.crownHeight(
            for: building, tallest: visiblePavilions(for: plot).max(by: { $0.h < $1.h }), district: CityAtlasLayout.kind(for: plot.node)
        ) : 0
        let overhang: CGFloat = complete ? 0.22 : 0.05
        return CityWorldBox(
            x: x - overhang, y: y - overhang, w: building.bw + 2 * overhang, d: building.bd + 2 * overhang,
            z1: min(building.h, Self.maxBuildingWorldHeight) * fraction + (complete ? 0.5 + crown : 0.1)
        ).projectedBounds
    }

    private func treeHitTarget(_ tree: Tree, bounds: CGRect, lollipop: Bool = false) -> CityHitTarget {
        let groundY = IsoProjection.project(tree.x, tree.y).y
        return .tree(x: tree.x, y: tree.y, z: (groundY - bounds.midY) / IsoProjection.fz,
                     bloomingCherry: Self.treeSpecies(for: tree, lollipop: lollipop).blooming)
    }

    func treeVisualBounds(_ tree: Tree, band: ZoomBand, lollipop: Bool = false) -> CGRect {
        if renderStyle == .voxel { return voxelTreeVisualBounds(tree, lollipop: lollipop) }
        let species = Self.treeSpecies(for: tree, lollipop: lollipop)
        let scale = species.isGiant ? 1 : max(0.65, (0.65 + tree.size * 0.6) / 2.75)
        let anchor = IsoProjection.project(tree.x, tree.y)
        if band != .province, let key = species.animatedKey,
           let rect = spriteAtlas.projectedSpriteBounds(key: key, at: anchor, scaleMultiplier: scale) { return rect }
        if let key = spriteAtlas.firstAvailableKey(species.staticKeys),
           let rect = spriteAtlas.projectedSpriteBounds(key: key, at: anchor, scaleMultiplier: scale) { return rect }
        return Self.treeDepthBox(x: tree.x, y: tree.y, size: tree.size, baseZ: 0).screen
    }

    private func drawWorldDepthItem(
        _ item: WorldDepthItem,
        context: inout GraphicsContext,
        shadows: CitySurfaceShadows,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        wind: TreeWind?,
        cpuLoad: Double,
        hitSink: CitySceneHitSink?
    ) {
        switch item {
        case let .forestTree(tree):
            // The ground pass has already painted the shadow.
            drawTree(context: &context, tree: tree, sample: sample, nightAttenuation: 1, band: band, wind: wind)
        case let .plotSlab(plot):
            drawPlotSlab(context: &context, plot: plot, sample: sample, lighting: lighting, band: band, shadows: shadows)
        case let .building(plot, building):
            drawPlotBuilding(context: &context, plot: plot, building: building, sample: sample, lighting: lighting, wind: wind)
        case let .plotTree(_, tree, lollipop, z):
            // The podium item paints this tree's shadow onto the slab top.
            drawTree(context: &context, tree: tree, sample: sample, lollipop: lollipop, band: band, wind: wind, surfaceZ: z)
        case let .civicPlot(plot):
            drawBasePlot(context: &context, plot: plot, sample: sample, lighting: lighting, band: band,
                         wind: wind, cpuLoad: cpuLoad, hitSink: hitSink)
        case let .lamp(point):
            drawStreetLampFixture(
                context: &context,
                point: point,
                sample: sample,
                lighting: lighting,
                multiplier: band == .street ? 1 : 0.7
            )
        case let .prop(prop):
            drawStreetProp(context: &context, prop: prop, sample: sample)
        case let .parkedCar(car):
            drawVehicle(context: &context, car: car, sample: sample, hazardOn: false)
        case let .titan(geometry, solid):
            drawTitanSolid(context: &context, sample: sample, geometry: geometry, solid: solid)
        }
    }
}

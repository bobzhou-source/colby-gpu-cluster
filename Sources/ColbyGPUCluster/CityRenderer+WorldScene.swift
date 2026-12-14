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
        case trafficSignal
        case stopSign
        case prop
        case titan
    }

    /// Every stationary vertical object of the world. Each one becomes a
    /// box in the per-frame `CityDepthScene`, interleaved with the live
    /// actors, vehicles and landmarks.
    enum WorldDepthItem {
        case forestTree(Tree, z: CGFloat)
        case plotSlab(CityPlot)
        case building(CityPlot, BuildingSpec)
        case plotTree(CityPlot, Tree, lollipop: Bool, z: CGFloat)
        case civicPlot(CityPlot)
        case lamp(CGPoint)
        /// Mast and arm sort as separate boxes: the arm overhangs the lane
        /// high above the traffic passing under it.
        case trafficSignalMast(CityPlacementPlan.TrafficSignalPost)
        case trafficSignalArm(CityPlacementPlan.TrafficSignalPost, CityTrafficControl.Aspect)
        case stopSign(CityPlacementPlan.StopSignPost)
        case prop(CityPlacementPlan.Prop)
        case titan(CityIsometricTitanGeometry, CityTitanSolid)

        var kind: WorldDepthKind {
            switch self {
            case .forestTree: .forestTree
            case .plotSlab: .plotSlab
            case .building: .building
            case .plotTree: .plotTree
            case .civicPlot: .civicPlot
            case .lamp: .lamp
            case .trafficSignalMast, .trafficSignalArm: .trafficSignal
            case .stopSign: .stopSign
            case .prop: .prop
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
            anchor: CityWorldAnchor(x: x, y: y, z: car.surfaceZ + 0.15),
            sortKey: IsoProjection.sortKey(x: x, y: y),
            box: .around(x: x, y: y, radius: 0.3, z0: car.surfaceZ + 0.15, z1: car.surfaceZ + 0.6),
            screenBounds: nil
        )
    }

    func voxelTrafficDescriptor(_ car: CityVehicle) -> CitySceneEntity {
        let center = car.voxelCenter
        return CitySceneEntity(
            id: car.id, anchor: CityWorldAnchor(x: center.x, y: center.y, z: car.surfaceZ),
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

    /// A wall separates from the trunk, not from the overhanging foliage.
    /// Only the projected overlap test sees the full crown.
    nonisolated static func treeDepthBox(_ tree: Tree, baseZ: CGFloat, lollipop: Bool = false) -> (box: CityWorldBox, screen: CGRect) {
        let model = CityVoxelTree.model(for: tree, lollipop: lollipop)
        let box = CityWorldBox.around(x: tree.x, y: tree.y, radius: model.trunkRadius(tree),
                                     z0: baseZ, z1: baseZ + model.height(tree))
        return (box, model.visualBounds(tree, baseZ: baseZ, includeWind: true))
    }

    /// Depth entries for every stationary vertical object. Plot podiums
    /// support the buildings and trees, which start at the slab's top, so
    /// the slab always paints first and anything north of it paints behind.
    nonisolated static func worldDepthEntries(
        plots: [CityPlot],
        forest: [Tree],
        lamps: [CGPoint],
        trafficSignals: [(post: CityPlacementPlan.TrafficSignalPost, aspect: CityTrafficControl.Aspect)] = [],
        stopSigns: [CityPlacementPlan.StopSignPost] = [],
        props: [CityPlacementPlan.Prop] = [],
        voxel: Bool = false,
        titan: CityIsometricTitanGeometry? = nil,
        titanSolids: [CityTitanSolid] = [],
        pavilions: (CityPlot) -> [BuildingSpec] = { $0.buildings },
        pavilionTop: (CityPlot, BuildingSpec) -> CGFloat? = { _, _ in nil },
        plotTrees: (CityPlot) -> [Tree] = { $0.trees },
        plotSurfaceZ: (CityPlot) -> CGFloat = { _ in CityScale.plotSlabHeight },
        forestSurfaceZ: (Tree) -> CGFloat = { _ in 0 },
        civicPose: (CityPlot) -> SitePose = { LandingSite(plot: $0).pose(for: $0, ruin: RuinTier.tier(for: $0)) }
    ) -> [WorldDepthEntry] {
        var entries: [WorldDepthEntry] = []
        entries.reserveCapacity(plots.count * 6 + forest.count + lamps.count + props.count + titanSolids.count)
        for plot in plots {
            if plot.isCivic {
                let pose = civicPose(plot)
                let z0 = pose.undersideZ
                let z1 = pose.deckZ + 14
                let box = CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z0: z0, z1: z1)
                entries.append(WorldDepthEntry(
                    box: box,
                    screenBounds: box.projectedBounds.insetBy(dx: -18, dy: -14),
                    priority: plot.x + plot.y,
                    item: .civicPlot(plot)
                ))
                continue
            }
            let plotZ = plotSurfaceZ(plot)
            entries.append(WorldDepthEntry(
                box: CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z0: 0, z1: plotZ),
                screenBounds: nil,
                priority: plot.x + plot.y,
                item: .plotSlab(plot)
            ))
            for building in pavilions(plot) {
                let height = min(building.h, maxBuildingWorldHeight)
                let shellTop = pavilionTop(plot, building)
                var envelope = voxel ? CityVoxelBuildings.worldBounds(plot: plot, building: building) : nil
                if let shellTop { envelope?.maxZ = shellTop }
                let box = CityWorldBox(
                    x: plot.x + building.ox,
                    y: plot.y + building.oy,
                    w: building.bw,
                    d: building.bd,
                    z0: plotZ,
                    z1: shellTop ?? envelope?.maxZ ?? (plotZ + height + 1.4)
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
                let geometry = treeDepthBox(tree, baseZ: plotZ)
                entries.append(WorldDepthEntry(
                    box: geometry.box,
                    screenBounds: geometry.screen,
                    priority: geometry.box.centroidKey,
                    item: .plotTree(plot, tree, lollipop: false, z: plotZ)
                ))
            }
        }
        for tree in forest {
            let z = forestSurfaceZ(tree)
            let geometry = treeDepthBox(tree, baseZ: z)
            entries.append(WorldDepthEntry(
                box: geometry.box,
                screenBounds: geometry.screen,
                priority: geometry.box.centroidKey,
                item: .forestTree(tree, z: z)
            ))
        }
        for lamp in lamps {
            let model = CityScale.Prop.streetLamp
            let box = CityWorldBox.around(x: lamp.x, y: lamp.y, radius: model.width / 2, z0: 0, z1: model.height)
            entries.append(WorldDepthEntry(
                box: box,
                screenBounds: box.projectedBounds.insetBy(dx: -4, dy: -4),
                priority: box.centroidKey,
                item: .lamp(lamp)
            ))
        }
        for (post, aspect) in trafficSignals {
            let mast = post.mastBox, arm = post.armBox
            entries.append(WorldDepthEntry(
                box: mast,
                screenBounds: mast.projectedBounds.insetBy(dx: -3, dy: -3),
                priority: mast.centroidKey,
                item: .trafficSignalMast(post)
            ))
            entries.append(WorldDepthEntry(
                box: arm,
                screenBounds: arm.projectedBounds.insetBy(dx: -3, dy: -3),
                priority: arm.centroidKey,
                item: .trafficSignalArm(post, aspect)
            ))
        }
        for post in stopSigns {
            let box = post.worldBox
            entries.append(WorldDepthEntry(
                box: box,
                screenBounds: box.projectedBounds.insetBy(dx: -3, dy: -3),
                priority: box.centroidKey,
                item: .stopSign(post)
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

    nonisolated static func islandFrontBox(pose: SitePose) -> CityWorldBox {
        let r = pose.site.footprint
        return CityWorldBox(x: r.maxX, y: r.minY, w: 0.4, d: r.height, z0: pose.undersideZ, z1: pose.deckZ)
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
        // Bodies cull to the culling rect; shadow casters to the rect grown
        // by their longest sun shadow, so neither pops at the edges.
        let keepout = chasm?.insetBy(dx: -1.5, dy: -1.5)
        func cullForest(_ trees: [Tree], _ bounds: (Tree) -> CGRect) -> [Tree] {
            var forest = trees
            for tree in Self.riverIslandTrees where bounds(tree).intersects(plan.visibleRect) { forest.append(tree) }
            if let keepout { forest.removeAll { keepout.contains(CGPoint(x: $0.x, y: $0.y)) } }
            return forest
        }
        let forest = cullForest(plan.visibleForest) { CitySceneStaticPaths.forestTreeProjectedBounds($0) }
        let shadowForest = cullForest(plan.shadowForest) { CitySceneStaticPaths.forestTreeShadowBounds($0) }
        let caster = shadowPainter(lighting)
        if voxelFrame != nil {
            for tree in shadowForest where staticPaths.forestSurfaceZ(tree) == 0 {
                drawVoxelTreeShadow(context: &ground, tree: tree, lollipop: false, z: 0)
            }
        } else if !shadowForest.isEmpty {
            var grove = RoundedShadows()
            for tree in shadowForest { grove.addTree(tree, lighting: lighting) }
            grove.draw(in: &ground, lighting: lighting)
        }
        // A lamp is a point foot under a pole: its head shows while the
        // foot is still below the bottom edge.
        var lamps: [CGPoint] = []
        var shadowLamps: [CGPoint] = []
        if band != .province {
            let lampHeight = CityScale.Prop.streetLamp.height
            let bodyRect = plan.visibleRect.insetBy(dx: -8, dy: -8)
                .union(plan.visibleRect.offsetBy(dx: 0, dy: lampHeight * IsoProjection.fz + 8))
            let shadow = CityLighting.castShadowMargin(height: lampHeight)
            let shadowRect = bodyRect.insetBy(dx: -shadow.width, dy: -shadow.height)
            for index in staticPaths.lampIndex.indices(intersecting: shadowRect) {
                let lamp = scape.lamps[index]
                guard !isCivicRoadPoint(lamp, chasm: chasm) else { continue }
                let foot = staticPaths.lampFeet[index]
                let point = CGPoint(x: lamp.0, y: lamp.1)
                guard roadCondition?.lampStage(at: point) != .reclaimed else { continue }
                shadowLamps.append(point)
                if bodyRect.contains(foot) { lamps.append(point) }
            }
        }
        // Traffic poles are as tall as lamps (signals) or read as street
        // furniture (STOP), and draw at the same bands as the lamps.
        func castsIntoView(_ bounds: CGRect, height: CGFloat) -> Bool {
            let shadow = CityLighting.castShadowMargin(height: height)
            return bounds.insetBy(dx: -shadow.width - 4, dy: -shadow.height - 4).intersects(plan.visibleRect)
        }
        var trafficSignals: [(post: CityPlacementPlan.TrafficSignalPost, aspect: CityTrafficControl.Aspect)] = []
        var shadowSignals: [CityPlacementPlan.TrafficSignalPost] = []
        var stopSigns: [CityPlacementPlan.StopSignPost] = []
        var shadowStopSigns: [CityPlacementPlan.StopSignPost] = []
        if band != .province {
            let placement = staticPaths.placement
            let control = scape.trafficControl
            for post in placement.trafficSignals where !isCivicRoadPoint((post.position.x, post.position.y), chasm: chasm) {
                let bounds = post.armBox.projectedBounds.union(post.mastBox.projectedBounds)
                guard castsIntoView(bounds, height: max(post.armBox.maxZ, post.mastBox.maxZ)) else { continue }
                shadowSignals.append(post)
                if bounds.intersects(plan.visibleRect) {
                    trafficSignals.append((post, control.aspect(forApproach: post.approach, at: wind.date)))
                }
            }
            for post in placement.stopSigns where !isCivicRoadPoint((post.position.x, post.position.y), chasm: chasm) {
                let bounds = post.worldBox.projectedBounds
                guard castsIntoView(bounds, height: post.worldBox.maxZ) else { continue }
                shadowStopSigns.append(post)
                if bounds.intersects(plan.visibleRect) { stopSigns.append(post) }
            }
        }
        var props: [CityPlacementPlan.Prop] = []
        var shadowProps: [CityPlacementPlan.Prop] = []
        if band == .street {
            func stillPresent(_ prop: CityPlacementPlan.Prop) -> Bool {
                guard !isCivicRoadPoint((prop.x, prop.y), chasm: chasm) else { return false }
                guard prop.z >= CityScale.plotSlabHeight,
                      let id = receiver(x: prop.x, y: prop.y, z: prop.z, plan: plan) else { return true }
                return !power.stage(for: id).removesBuildings
            }
            props = plan.visibleProps.filter(stillPresent)
            shadowProps = plan.shadowProps.filter(stillPresent)
        }
        let shadows = queue.shadows
        for lamp in shadowLamps {
            caster.drawStreetLampFixture(context: &ground, point: lamp, sample: sample, lighting: lighting,
                                         multiplier: band == .street ? 1 : 0.7)
        }
        for post in shadowSignals {
            caster.drawTrafficSignal(context: &ground, post: post, part: .whole, sample: sample)
        }
        for post in shadowStopSigns {
            caster.drawStopSign(context: &ground, post: post, sample: sample)
        }
        for prop in shadowProps {
            if let id = receiver(x: prop.x, y: prop.y, z: prop.z, plan: plan) {
                shadows.add(on: id) { ctx in caster.drawStreetProp(context: &ctx, prop: prop, sample: sample) }
                continue
            }
            // A prop on an off-screen podium shades only that podium.
            let onHiddenPodium = prop.z >= CityScale.plotSlabHeight && scape.sortedPlots.contains { plot in
                !plot.isCivic && prop.x >= plot.x && prop.x < plot.x + plot.w && prop.y >= plot.y && prop.y < plot.y + plot.d
            }
            if !onHiddenPodium { caster.drawStreetProp(context: &ground, prop: prop, sample: sample) }
        }
        let titanVisible = voxelFrame == nil && !hasTitanSprite && plan.visibleRect.intersects(golemPose.renderBounds)
        let titanSolids = titanVisible
            ? (golemPose.groundedSolids + golemPose.dynamicSolids).filter { $0 != golemPose.neck && $0 != golemPose.head }
            : []
        let entries = Self.worldDepthEntries(
            plots: plan.visiblePlots,
            forest: forest,
            lamps: lamps,
            trafficSignals: trafficSignals,
            stopSigns: stopSigns,
            props: props,
            voxel: renderStyle == .voxel,
            titan: titanVisible ? golemPose : nil,
            titanSolids: titanSolids,
            pavilions: { visiblePavilions(for: $0) },
            pavilionTop: { pavilionShellTop(plot: $0, building: $1) },
            plotTrees: { plot in
                let stage = densityStage(for: plot)
                return plot.trees.filter { CityDensity.isRevealed($0.revealStage, at: stage) }
            },
            plotSurfaceZ: { power.stage(for: $0.id) == .reclaimed ? 0 : CityScale.plotSlabHeight },
            forestSurfaceZ: { voxelFrame == nil ? 0 : staticPaths.forestSurfaceZ($0) },
            civicPose: { sitePose(for: $0) }
        )
        let bodyCull = plan.visibleRect.insetBy(dx: -6, dy: -6)
        for entry in entries {
            let item = entry.item
            // A visible plot can extend several screens past the camera.
            // Casts use their own expanded view; cull only the actual body.
            if voxelFrame != nil, let screen = entry.screenBounds, !bodyCull.intersects(screen) {
                switch item {
                case .building, .plotTree, .forestTree, .lamp, .prop: continue
                default: break
                }
            }
            let cpuLoad: Double
            if case let .civicPlot(plot) = item {
                cpuLoad = cpuLoadByPlotID[plot.id] ?? 0
                if renderStyle == .voxel {
                    enqueueVoxelCivicPlot(queue: &queue, plot: plot, sample: sample, caster: caster,
                                          lighting: lighting, band: band, wind: wind, cpuLoad: cpuLoad,
                                          visible: plan.visibleRect, hitSink: hitSink)
                    continue
                }
            } else {
                cpuLoad = 0
            }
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
            if band == .province || renderStyle != .voxel {
                bounds = buildingVisualBounds(plot: plot, building: building)
                target = bounds.map { _ in .plot(plot.id) }
            }
        case let .forestTree(tree, z):
            let body = treeVisualBounds(tree, band: band).offsetBy(dx: 0, dy: -z * IsoProjection.fz)
            bounds = body
            target = treeHitTarget(tree, bounds: body)
        case let .plotTree(_, tree, lollipop, z):
            let body = treeVisualBounds(tree, band: band, lollipop: lollipop).offsetBy(dx: 0, dy: -z * IsoProjection.fz)
            bounds = body
            target = treeHitTarget(tree, bounds: body, lollipop: lollipop)
        case .titan:
            target = .titan
        default:
            break // Illustrated civic islands record their subparts as they paint.
        }
        return CitySceneEntity(
            sortKey: entry.priority, box: entry.box, screenBounds: entry.screenBounds,
            projectedVisualBounds: bounds, hitTarget: target, hitsProjectedBox: solid
        )
    }

    private func buildingVisualBounds(plot: CityPlot, building: BuildingSpec) -> CGRect? {
        if renderStyle == .voxel || ruinTier(for: plot) != nil || power.stage(for: plot.id) != .maintained {
            return voxelBuildingVisualBounds(plot: plot, building: building)
        }
        let tiers = max(1, building.tiers.count)
        let visible = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tiers, stage: densityStage(for: plot))
        let complete = visible >= tiers
        let x = plot.x + building.ox, y = plot.y + building.oy
        let anchor = IsoProjection.project(x + building.bw / 2, y + building.bd / 2)
        if complete, let key = buildingSpriteKey(for: plot, buildingIndex: plot.buildings.firstIndex(of: building) ?? 0),
           let entry = spriteAtlas.entry(forKey: key) {
            let scale = entry.footprintWidth.map { $0 > 0 ? (building.bw + building.bd) / CGFloat($0) : 1 } ?? 1
            if let rect = spriteAtlas.projectedSpriteBounds(key: key, at: anchor, scaleMultiplier: scale) { return rect }
        }
        let fraction = !complete && building.tiers.indices.contains(visible - 1) ? building.tiers[visible - 1].f1 : 1
        let crown = complete ? Self.crownHeight(
            for: building, tallest: visiblePavilions(for: plot).max(by: { $0.h < $1.h }), district: CityAtlasLayout.kind(for: plot.node)
        ) : 0
        let overhang: CGFloat = 0.22
        return CityWorldBox(
            x: x - overhang, y: y - overhang, w: building.bw + 2 * overhang, d: building.bd + 2 * overhang,
            z1: min(building.h, Self.maxBuildingWorldHeight) * fraction + 0.5 + crown
        ).projectedBounds
    }

    private func treeHitTarget(_ tree: Tree, bounds: CGRect, lollipop: Bool = false) -> CityHitTarget {
        let groundY = IsoProjection.project(tree.x, tree.y).y
        return .tree(x: tree.x, y: tree.y, z: (groundY - bounds.midY) / IsoProjection.fz,
                     bloomingCherry: Self.treeSpecies(for: tree, lollipop: lollipop).blooming)
    }

    func treeVisualBounds(_ tree: Tree, band: ZoomBand, lollipop: Bool = false) -> CGRect {
        let model = CityVoxelTree.model(for: tree, lollipop: lollipop)
        if renderStyle == .voxel { return model.visualBounds(tree) }
        let species = Self.treeSpecies(for: tree, lollipop: lollipop)
        let anchor = IsoProjection.project(tree.x, tree.y)
        let height = model.height(tree)
        if band != .province, let key = species.animatedKey,
           let rect = spriteAtlas.projectedSpriteBounds(key: key, at: anchor,
                                                       scaleMultiplier: treeSpriteScale(key, anchor: anchor, height: height)) { return rect }
        if let key = spriteAtlas.firstAvailableKey(species.staticKeys),
           let rect = spriteAtlas.projectedSpriteBounds(key: key, at: anchor,
                                                       scaleMultiplier: treeSpriteScale(key, anchor: anchor, height: height)) { return rect }
        return model.visualBounds(tree)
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
        case let .forestTree(tree, z):
            if z > 0, let surface = staticPaths.forestShadowReceiver(tree) {
                var shelf = context
                shelf.clip(to: surface)
                drawVoxelTreeShadow(context: &shelf, tree: tree, lollipop: false, z: z, layer: .contact)
            }
            drawTree(context: &context, tree: tree, sample: sample, nightAttenuation: 1, band: band, wind: wind, surfaceZ: z)
        case let .plotSlab(plot):
            drawPlotSlab(context: &context, plot: plot, sample: sample, lighting: lighting, band: band, shadows: shadows)
        case let .building(plot, building):
            var buildingContext = context
            if power.brownout(plot.id), power.stage(for: plot.id) == .maintained {
                buildingContext.addFilter(.brightness(-0.19))
            }
            drawPlotBuilding(context: &buildingContext, plot: plot, building: building, sample: sample,
                             lighting: lighting, band: band, wind: wind, hitSink: hitSink)
        case let .plotTree(_, tree, lollipop, z):
            // The podium item paints this tree's shadow onto the slab top.
            drawTree(context: &context, tree: tree, sample: sample, lollipop: lollipop, band: band, wind: wind, surfaceZ: z)
        case let .civicPlot(plot):
            var island = context
            if power.brownout(plot.id) { island.addFilter(.brightness(-0.19)) }
            drawBasePlot(context: &island, plot: plot, sample: sample, lighting: lighting, band: band,
                         wind: wind, cpuLoad: cpuLoad, hitSink: hitSink)
            if let failure = power.failure(plot.id), let hall = plot.civicArchetype.halls.max(by: { $0.roofH < $1.roofH }) {
                let time = reduceMotion ? 0 : wind?.date.timeIntervalSinceReferenceDate ?? 0
                let deckZ = sitePose(for: plot).deckZ
                let roof = CityWorldAnchor(x: plot.x + hall.footprint.midX, y: plot.y + hall.footprint.midY,
                                           z: deckZ + hall.roofH)
                drawRoofEvent(&context, anchor: roof, failure: failure, sample: sample, time: time, wind: voxelFrame?.mood.wind ?? 0)
            }
        case let .lamp(point):
            drawStreetLampFixture(
                context: &context,
                point: point,
                sample: sample,
                lighting: lighting,
                multiplier: band == .street ? 1 : 0.7
            )
        case let .trafficSignalMast(post):
            drawTrafficSignal(context: &context, post: post, part: .mast, sample: sample)
        case let .trafficSignalArm(post, aspect):
            drawTrafficSignal(context: &context, post: post, part: .arm(aspect), sample: sample)
        case let .stopSign(post):
            drawStopSign(context: &context, post: post, sample: sample)
        case let .prop(prop):
            drawStreetProp(context: &context, prop: prop, sample: sample)
        case let .titan(geometry, solid):
            drawTitanSolid(context: &context, sample: sample, geometry: geometry, solid: solid)
        }
    }
}

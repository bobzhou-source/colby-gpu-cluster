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
        pavilions: (CityPlot) -> [BuildingSpec] = { $0.buildings },
        pavilionTop: (CityPlot, BuildingSpec) -> CGFloat? = { _, _ in nil },
        plotTrees: (CityPlot) -> [Tree] = { $0.trees },
        plotSurfaceZ: (CityPlot) -> CGFloat = { _ in CityScale.plotSlabHeight },
        forestSurfaceZ: (Tree) -> CGFloat = { _ in 0 },
        civicPose: (CityPlot) -> SitePose = { LandingSite(plot: $0).pose(for: $0, ruin: RuinTier.tier(for: $0)) }
    ) -> [WorldDepthEntry] {
        var entries: [WorldDepthEntry] = []
        entries.reserveCapacity(plots.count * 6 + forest.count + lamps.count + props.count)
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
                let shellTop = pavilionTop(plot, building)
                var envelope = CityVoxelBuildings.worldBounds(plot: plot, building: building)
                if let shellTop { envelope.maxZ = shellTop }
                let box = CityWorldBox(
                    x: plot.x + building.ox,
                    y: plot.y + building.oy,
                    w: building.bw,
                    d: building.bd,
                    z0: plotZ,
                    z1: envelope.maxZ
                )
                entries.append(WorldDepthEntry(
                    box: box,
                    // Pixel-art roofs and gables overhang the extruded box.
                    screenBounds: envelope.projectedBounds,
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
        return entries
    }

    nonisolated static func islandFrontBox(pose: SitePose) -> CityWorldBox {
        let r = pose.site.footprint
        return CityWorldBox(x: r.maxX, y: r.minY, w: 0.4, d: r.height, z0: pose.undersideZ, z1: pose.deckZ)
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
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        chasm: CGRect?,
        wind: TreeWind,
        cpuLoadByPlotID: [String: Double],
        hitSink: CitySceneHitSink?
    ) {
        // Bodies cull to the culling rect; shadow casters to the rect grown
        // by their longest sun shadow, so neither pops at the edges.
        let keepout = chasm?.insetBy(dx: -1.5, dy: -1.5)
        func cullForest(_ trees: [Tree], _ bounds: (Tree) -> CGRect) -> [Tree] {
            var forest = trees
            for tree in Self.riverIslandTrees where bounds(tree).intersects(plan.visibleRect) { forest.append(tree) }
            if let keepout { forest.removeAll { keepout.contains(CGPoint(x: $0.x, y: $0.y)) } }
            return forest.filter { tree in
                let r = CityVoxelTree.model(for: tree).trunkRadius(tree)
                return roadCondition?.permitsProp(CGRect(x: tree.x - r, y: tree.y - r, width: 2 * r, height: 2 * r)) != false
            }
        }
        let forest = cullForest(plan.visibleForest) { CitySceneStaticPaths.forestTreeProjectedBounds($0) }
        let shadowForest = cullForest(plan.shadowForest) { CitySceneStaticPaths.forestTreeShadowBounds($0) }
        let caster = shadowPainter(lighting)
        queue.shadows.add { ctx in
            for tree in shadowForest where staticPaths.forestSurfaceZ(tree) == 0 {
                caster.drawVoxelTreeShadow(context: &ctx, tree: tree, lollipop: false, z: 0)
            }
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
                guard roadCondition?.permitsLamp(at: point) != false,
                      roadCondition?.permitsProp(CityWorldLayout.lampFootprint(point)) != false else { continue }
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
                guard roadCondition?.permitsProp(post.footprint, attachedTo: control.approaches[post.approach].stopLine) != false else { continue }
                let bounds = post.armBox.projectedBounds.union(post.mastBox.projectedBounds)
                guard castsIntoView(bounds, height: max(post.armBox.maxZ, post.mastBox.maxZ)) else { continue }
                shadowSignals.append(post)
                if bounds.intersects(plan.visibleRect) {
                    trafficSignals.append((post, control.aspect(forApproach: post.approach, at: wind.date)))
                }
            }
            for post in placement.stopSigns where !isCivicRoadPoint((post.position.x, post.position.y), chasm: chasm) {
                guard roadCondition?.permitsProp(post.footprint, attachedTo: control.approaches[post.approach].stopLine) != false else { continue }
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
                guard !isCivicRoadPoint((prop.x, prop.y), chasm: chasm),
                      roadCondition?.permitsProp(prop.rotatedFootprintRect, attachedTo: prop.roadAnchor) != false else { return false }
                guard prop.z >= CityScale.plotSlabHeight,
                      let id = receiver(x: prop.x, y: prop.y, z: prop.z, plan: plan) else { return true }
                return !power.stage(for: id).removesBuildings
            }
            props = plan.visibleProps.filter(stillPresent)
            shadowProps = plan.shadowProps.filter(stillPresent)
        }
        let shadows = queue.shadows
        shadows.add { ctx in
            for lamp in shadowLamps {
                caster.drawStreetLampFixture(context: &ctx, point: lamp, sample: sample, lighting: lighting,
                                             multiplier: band == .street ? 1 : 0.7)
            }
            for post in shadowSignals { caster.drawTrafficSignal(context: &ctx, post: post, part: .whole, sample: sample) }
            for post in shadowStopSigns { caster.drawStopSign(context: &ctx, post: post, sample: sample) }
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
            if !onHiddenPodium { shadows.add { ctx in caster.drawStreetProp(context: &ctx, prop: prop, sample: sample) } }
        }
        let entries = Self.worldDepthEntries(
            plots: plan.visiblePlots,
            forest: forest,
            lamps: lamps,
            trafficSignals: trafficSignals,
            stopSigns: stopSigns,
            props: props,
            pavilions: { visiblePavilions(for: $0) },
            pavilionTop: { pavilionShellTop(plot: $0, building: $1) },
            plotTrees: { plot in
                let stage = densityStage(for: plot)
                return plot.trees.filter { CityDensity.isRevealed($0.revealStage, at: stage) }
            },
            plotSurfaceZ: { power.stage(for: $0.id) == .reclaimed ? 0 : CityScale.plotSlabHeight },
            forestSurfaceZ: { staticPaths.forestSurfaceZ($0) },
            civicPose: { sitePose(for: $0) }
        )
        let bodyCull = plan.visibleRect.insetBy(dx: -6, dy: -6)
        for entry in entries {
            let item = entry.item
            // A visible plot can extend several screens past the camera.
            // Casts use their own expanded view; cull only the actual body.
            if let screen = entry.screenBounds, !bodyCull.intersects(screen) {
                switch item {
                case .building, .plotTree, .forestTree, .lamp, .prop: continue
                default: break
                }
            }
            if case let .civicPlot(plot) = item {
                enqueueVoxelCivicPlot(queue: &queue, plot: plot, sample: sample, caster: caster,
                                      lighting: lighting, band: band, wind: wind, cpuLoad: cpuLoadByPlotID[plot.id] ?? 0,
                                      visible: plan.visibleRect, hitSink: hitSink)
                continue
            }
            let entity = hitSink == nil
                ? CitySceneEntity(sortKey: entry.priority, box: entry.box, screenBounds: entry.screenBounds)
                : worldEntity(entry, band: band)
            queue.enqueue(entity) { [self] ctx in
                drawWorldDepthItem(item, context: &ctx, shadows: shadows, sample: sample, lighting: lighting, band: band,
                                   wind: wind, hitSink: hitSink)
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
            if band == .province {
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
        default:
            break // Illustrated civic islands record their subparts as they paint.
        }
        return CitySceneEntity(
            sortKey: entry.priority, box: entry.box, screenBounds: entry.screenBounds,
            projectedVisualBounds: bounds, hitTarget: target, hitsProjectedBox: solid
        )
    }

    private func buildingVisualBounds(plot: CityPlot, building: BuildingSpec) -> CGRect? {
        return voxelBuildingVisualBounds(plot: plot, building: building)
    }

    private func treeHitTarget(_ tree: Tree, bounds: CGRect, lollipop: Bool = false) -> CityHitTarget {
        let groundY = IsoProjection.project(tree.x, tree.y).y
        return .tree(x: tree.x, y: tree.y, z: (groundY - bounds.midY) / IsoProjection.fz,
                     bloomingCherry: Self.treeSpecies(for: tree, lollipop: lollipop).blooming)
    }

    func treeVisualBounds(_ tree: Tree, band: ZoomBand, lollipop: Bool = false) -> CGRect {
        let model = CityVoxelTree.model(for: tree, lollipop: lollipop)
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
            // Power affects emission, not sunlight reflected by unpowered masonry.
            drawPlotBuilding(context: &context, plot: plot, building: building, sample: sample,
                             lighting: lighting, band: band, wind: wind, hitSink: hitSink)
        case let .plotTree(_, tree, lollipop, z):
            // The podium item paints this tree's shadow onto the slab top.
            drawTree(context: &context, tree: tree, sample: sample, lollipop: lollipop, band: band, wind: wind, surfaceZ: z)
        case .civicPlot: break // Civic islands enqueue independently sorted parts.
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
        }
    }
}

extension CityRenderer {
    func densityStage(for plot: CityPlot) -> Int {
        densityStages[plot.id] ?? 0
    }

    /// Buildings revealed on this plot at its settled density stage.
    func visiblePavilions(for plot: CityPlot) -> [BuildingSpec] {
        guard power.stage(for: plot.id) != .reclaimed else { return [] }
        let stage = densityStage(for: plot)
        return plot.buildings.filter { CityDensity.isRevealed($0.revealStage, at: stage) }
    }

    private func pavilionIndex(for plot: CityPlot) -> BuildingPlan.PavilionIndex? {
        buildingPlans[BuildingID(plotID: plot.id, slot: 0)]?.index
    }

    private func pavilionSlot(for plot: CityPlot, building: BuildingSpec) -> Int {
        pavilionIndex(for: plot)?.slot(for: building) ?? plot.buildings.firstIndex(of: building) ?? 0
    }

    /// The plot's tallest revealed pavilion, but only once every one of its
    /// massing tiers has landed - live smoke and gauges anchor to a finished
    /// chimney mouth, never a rising shell.
    func completedChimneyHost(for plot: CityPlot) -> BuildingSpec? {
        guard power.stage(for: plot.id) == .maintained else { return nil }
        let stage = densityStage(for: plot)
        if let index = pavilionIndex(for: plot), index.stage == stage { return index.chimney.map { plot.buildings[$0] } }
        guard let building = visiblePavilions(for: plot).max(by: { $0.h < $1.h }) else { return nil }
        let tierCount = max(1, building.tiers.count)
        let visible = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tierCount, stage: stage)
        return visible >= tierCount ? building : nil
    }

    /// The tallest fully built pavilion: it carries the plot's era crown
    /// (scaffold, cupola, spire) even while taller towers are still rising.
    func eraHost(for plot: CityPlot) -> BuildingSpec? {
        guard power.stage(for: plot.id) == .maintained else { return nil }
        let stage = densityStage(for: plot)
        if let index = pavilionIndex(for: plot), index.stage == stage { return index.eraHost.map { plot.buildings[$0] } }
        var host: BuildingSpec?
        for building in plot.buildings where CityDensity.isRevealed(building.revealStage, at: stage) {
            let tiers = max(1, building.tiers.count)
            guard CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tiers, stage: stage) >= tiers,
                  host.map({ $0.h < building.h }) ?? true
            else { continue }
            host = building
        }
        return host
    }

    nonisolated static let maxBuildingWorldHeight: CGFloat = 20

    /// Buildings gaining tiers across a density transition, in the settled
    /// plot's array order, with their start and end heights.
    nonisolated static func constructionRising(
        plot: CityPlot,
        transition: CityWorldSimulation.DensityTransition
    ) -> [(building: BuildingSpec, from: CGFloat, to: CGFloat)] {
        func height(_ building: BuildingSpec, tiers visibleTiers: Int, of tierCount: Int) -> CGFloat {
            guard visibleTiers > 0 else { return 0 }
            let fraction: CGFloat = visibleTiers >= tierCount
                ? 1
                : building.tiers.indices.contains(visibleTiers - 1) ? building.tiers[visibleTiers - 1].f1 : 1
            return min(building.h, maxBuildingWorldHeight) * fraction
        }
        // Rising shells keep the settled plot's array order: the base layer
        // draws revealed buildings in the same sequence, so construction
        // never disagrees with the painter order the plot settles into.
        var rising: [(building: BuildingSpec, from: CGFloat, to: CGFloat)] = []
        for building in plot.buildings where CityDensity.isRevealed(building.revealStage, at: transition.toStage) {
            let tierCount = max(1, building.tiers.count)
            let fromTiers = CityDensity.isRevealed(building.revealStage, at: transition.fromStage)
                ? CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tierCount, stage: transition.fromStage)
                : 0
            let toTiers = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tierCount, stage: transition.toStage)
            guard toTiers > fromTiers else { continue }
            rising.append((
                building,
                height(building, tiers: fromTiers, of: tierCount),
                height(building, tiers: toTiers, of: tierCount)
            ))
        }
        return rising
    }

    private typealias RisingBuilding = (building: BuildingSpec, from: CGFloat, to: CGFloat)

    nonisolated static func constructionEase(progress: CGFloat, slot: Int, count: Int) -> CGFloat {
        let delay = count > 1 ? 0.4 * CGFloat(slot) / CGFloat(count - 1) : 0
        let local = min(max((progress - delay) / (1 - delay), 0), 1)
        return local * local * (3 - 2 * local)
    }

    nonisolated static func constructionProgress(_ transition: CityWorldSimulation.DensityTransition, at date: Date) -> CGFloat {
        let raw = date.timeIntervalSince(transition.start) / CityWorldSimulation.densityTransitionDuration
        return CGFloat(min(max(raw, 0), 1))
    }

    /// Buildings gained between a transition's stages rise out of the pad in
    /// the live overlay while the retained base keeps the settled city. The
    /// geometry and colors mirror `drawBasePlot` exactly, so the animation's
    /// final frame matches the next settled base render pixel-for-pixel.
    func drawConstruction(
        context: inout GraphicsContext,
        plot: CityPlot,
        transition: CityWorldSimulation.DensityTransition,
        date: Date,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        policy: CityWorldPolicy,
        speedMultiplier: Double = 1.0,
        shadows: CitySurfaceShadows? = nil
    ) {
        guard power.stage(for: plot.id) == .maintained, ruinTier(for: plot) == nil, date >= transition.start else { return }
        let progress = Self.constructionProgress(transition, at: date)
        let rising = Self.constructionRising(plot: plot, transition: transition)
        guard !rising.isEmpty else { return }
        for (slot, item) in rising.enumerated() {
            // Staggered rise: earlier slots break ground first, everyone
            // lands together by the end of the transition window.
            let eased = Self.constructionEase(progress: progress, slot: slot, count: rising.count)
            guard let pavilion = risingVoxelPavilion(item, on: plot, transition: transition, eased: eased, sample: sample)
            else { continue }
            var layer = context
            if reduceMotion { layer.opacity = Double(eased) }
            shadows?.rising[plot.id, default: []].append(item.building)
            drawVoxelPavilion(context: &layer, plot: plot, building: item.building, pavilion: pavilion)
            if let site = pavilion.scaffold {
                drawVoxelScaffold(context: &layer, plot: plot, building: item.building, site: site)
            }
        }
        guard band != .province, let building = rising.first?.building else { return }
        drawConstructionProps(context: &context, plot: plot, building: building)
    }

    private func drawConstructionProps(context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec) {
        let x = plot.x + building.ox, y = plot.y + building.oy, z = CityScale.plotSlabHeight
        let pallet = CityScale.Prop.loadingPallet
        let px = min(x + building.bw + 0.95, plot.x + plot.w - pallet.length / 2)
        let py = y + building.bd * 0.35
        drawVoxel(context: &context, key: "prop.loading-pallet", at: IsoProjection.project(px, py, z), surfaceZ: z) {
            CityVoxelProps.loadingPallet()
        }
        let foot = CityScale.world(CityVoxelProps.constructionCraneFoot)
        let gap = foot / 2 + 0.26
        let slab = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
        for side in 0..<4 {
            let (cx, cy, angle) = switch side {
            case 0: (x + building.bw + gap, y + building.bd * 0.82, 8)
            case 1: (x + building.bw * 0.82, y + building.bd + gap, 12)
            case 2: (x - gap, y + building.bd * 0.82, 0)
            default: (x + building.bw * 0.82, y - gap, 4)
            }
            let footprint = CGRect(x: cx - foot / 2, y: cy - foot / 2, width: foot, height: foot)
            guard slab.contains(footprint),
                  staticPaths.occupancy.isClear(rect: footprint, clearances: Self.hammererBlockers) else { continue }
            drawVoxel(context: &context, key: "prop.crane.voxel", at: IsoProjection.project(cx, cy, z),
                      angle: angle, surfaceZ: z, build: CityVoxelProps.constructionCrane)
            break
        }
    }

    /// What the hammerer's standing spot must clear on the podium.
    static let hammererBlockers: [CityOccupancy.Tag: CGFloat] = [
        .building: 0.2, .shop: 0.25, .tree: 0.2, .lamp: 0.2, .prop: 0.2, .fixture: 0.2,
        .parkedCar: 0.2, .activity: 0.2, .road: 0.1,
    ]

    /// The bedrock receives the civic shadows, then the hall wings, tree
    /// trunks, courtyard furniture and silo sort against the rest of the city.
    func enqueueVoxelCivicPlot(
        queue: inout CityLiveQueue, plot: CityPlot, sample: CityPalette.Sample, caster: CityRenderer,
        lighting: CityLighting.Sample, band: ZoomBand, wind: TreeWind, cpuLoad: Double,
        visible: CGRect, hitSink: CitySceneHitSink?
    ) {
        let type = plot.civicArchetype
        let tier = ruinTier(for: plot)
        let time = wind.date.timeIntervalSinceReferenceDate
        let pose = sitePose(for: plot)
        let floatZ = pose.lift
        let slabZ = pose.deckZ
        let offset = CGPoint(x: (plot.x - plot.y) * IsoProjection.s, y: (plot.x + plot.y) * IsoProjection.fy)
        let islandID = "island.\(plot.id)"
        let decay = power.stage(for: plot.id)
        let interactive = hitSink != nil
        let target: CityHitTarget? = interactive ? .civicIsland(plot.id) : nil
        let trees = plot.trees
        let hasWings = type == .courtyard
        let hasFountain = hasWings && decay < .derelict
        let hasRack = type == .workshop && band == .street && tier == nil && decay == .maintained
        let hallCount = hasWings ? type.halls.count : 1
        let failure = power.failure(plot.id)
        let collapsed = tier == .collapsed || decay == .derelict
        let ownPennant = band != .province && telemetry?[plot.id]?.isOwn == true && tier?.dark != true && decay == .maintained
        let fountain = Self.civicFountainCenter
        let rack = CityVoxelCivic.workshopRackSpot

        func deckContext(_ context: GraphicsContext) -> GraphicsContext {
            var ctx = context
            ctx.translateBy(x: offset.x, y: offset.y - slabZ * IsoProjection.fz)
            return ctx
        }
        func box(_ rect: CGRect, height: CGFloat) -> CityWorldBox {
            CityWorldBox(x: plot.x + rect.minX, y: plot.y + rect.minY, w: rect.width, d: rect.height,
                         z0: slabZ, z1: slabZ + height)
        }
        func propBox(_ point: CGPoint, _ dimensions: CityScale.Extent) -> CityWorldBox {
            box(CGRect(x: point.x - dimensions.length / 2, y: point.y - dimensions.width / 2,
                       width: dimensions.length, height: dimensions.width), height: dimensions.height)
        }

        let islandBox = pose.islandBox
        let bodyScreen = islandBox.projectedBounds.insetBy(dx: -14, dy: -18)
        let islandScreen = bodyScreen.union(pose.site.sweptBounds.projectedBounds)
        if visible.intersects(islandScreen) {
            queue.enqueue(CitySceneEntity(id: islandID, sortKey: plot.x + plot.y, box: islandBox,
                                          screenBounds: islandScreen, projectedVisualBounds: bodyScreen,
                                          hitTarget: target, hitsProjectedBox: interactive)) { [self] ctx in
                var ground = ctx
                drawCivicIsland(context: &ground, plot: plot, pose: pose, sample: sample, time: time, load: cpuLoad)
                if let field = voxelFrame {
                    let deck = LightReceiver(footprint: pose.site.footprint, elevation: slabZ, material: .deck)
                    var lit = ground
                    lit.clip(to: deck.path)
                    field.drawPools(context: &lit, receiver: deck)
                }
                if let tier, tier.dark, decay < .overgrown {
                    var ruin = ground
                    ruin.translateBy(x: 0, y: -floatZ * IsoProjection.fz)
                    drawRuinPodium(context: &ruin, plot: plot, z: CivicArchetype.slabHeight, tier: tier, sample: sample)
                }
                drawSuccession(context: &ground, plot: plot, z: slabZ, stage: decay, sample: sample)
                guard decay != .reclaimed else { return }
                var receiver = deckContext(ctx)
                receiver.clip(to: Self.surfacePath(x: 0, y: 0, w: plot.w, d: plot.d, z: 0))
                for index in 0..<hallCount {
                    caster.drawVoxelCivicHalls(context: &receiver, plot: plot, sample: sample, shadow: true,
                                              courtyardWing: hasWings ? index : nil)
                }
                caster.drawVoxelCivicSilo(context: &receiver, plot: plot, sample: sample, shadow: true)
                for tree in trees {
                    let local = Tree(x: tree.x - plot.x, y: tree.y - plot.y, size: tree.size)
                    caster.drawVoxelTreeShadow(context: &receiver, tree: local, lollipop: tree.y >= plot.y + 12, z: 0)
                }
                if hasFountain {
                    drawVoxelShadow(context: &receiver, key: pose.powered ? Self.fountainShadowKey : "prop.fountain.dry",
                                    at: IsoProjection.project(fountain.x, fountain.y)) {
                        CityVoxelProps.fountain(frame: 0, waterOn: pose.powered)
                    }
                }
                if hasRack {
                    drawVoxelShadow(context: &receiver, key: "prop.server-rack", at: IsoProjection.project(rack.x, rack.y),
                                    build: CityVoxelProps.serverRack)
                }
            }
        }
        guard decay != .reclaimed else { return }
        for index in 0..<hallCount {
            let wing = hasWings ? index : nil
            let mass = type.halls[index]
            let height = collapsed ? CityScale.world(CityVoxelRuins.shellTop(bottom: 0, eave: CityScale.texels(mass.h), stage: decay))
                : index == 0 ? type.maxHeight : mass.roofH + 0.1
            let hall = box(wing == nil ? CityVoxelCivic.hallFootprint(type) : mass.footprint, height: height)
            let screen = hall.projectedBounds.insetBy(dx: -8, dy: tier == nil ? -8 : -54)
            guard visible.intersects(screen) else { continue }
            queue.enqueue(CitySceneEntity(id: "\(islandID).hall.\(index)", sortKey: hall.centroidKey, box: hall,
                                          screenBounds: screen, hitTarget: target, hitsProjectedBox: interactive)) { [self] ctx in
                var body = deckContext(ctx)
                CityVoxelStack.withHeroLightOriginOffset(offset, worldZ: slabZ) {
                    drawVoxelCivicHalls(context: &body, plot: plot, sample: sample, shadow: false, courtyardWing: wing)
                }
                if let tier, decay == .maintained, wing == nil || index == CityVoxelCivic.ruinHallIndex(type) {
                    let mouth = CityVoxelCivic.ruinAshAnchor(type, tier: tier)
                    let gust = voxelFrame?.mood.wind ?? 0
                    if tier == .abandoned {
                        drawRuinRibbon(context: &body, x: mouth.x, y: mouth.y, z: mouth.z, sample: sample, wind: gust)
                    } else {
                        drawRuinAsh(context: &body, at: IsoProjection.project(mouth.x, mouth.y, mouth.z),
                                    seed: CityRandom.stringHash(plot.id), sample: sample, time: time, wind: gust, tier: tier)
                    }
                }
                if let failure, index == 0, let peak = type.halls.max(by: { $0.roofH < $1.roofH }) {
                    let roof = CityWorldAnchor(x: plot.x + peak.footprint.midX, y: plot.y + peak.footprint.midY, z: slabZ + peak.roofH)
                    drawRoofEvent(&ctx, anchor: roof, failure: failure, sample: sample,
                                  time: reduceMotion ? 0 : time, wind: voxelFrame?.mood.wind ?? 0)
                }
            }
        }
        for (index, tree) in trees.enumerated() {
            let formal = tree.y >= plot.y + 12
            // Preserve the lot-local species/pose seed used by the civic scenery.
            let local = Tree(x: tree.x - plot.x, y: tree.y - plot.y, size: tree.size)
            let model = CityVoxelTree.model(for: local, lollipop: formal)
            let treeBox = CityWorldBox.around(x: tree.x, y: tree.y, radius: model.trunkRadius(local),
                                             z0: slabZ, z1: slabZ + model.height(local))
            let screen = model.visualBounds(local, baseZ: slabZ, includeWind: true).offsetBy(dx: offset.x, dy: offset.y)
            guard visible.intersects(screen) else { continue }
            let treeTarget: CityHitTarget? = interactive
                ? .tree(x: tree.x, y: tree.y, z: (IsoProjection.project(tree.x, tree.y).y - screen.midY) / IsoProjection.fz,
                        bloomingCherry: Self.treeSpecies(for: local, lollipop: formal).blooming)
                : nil
            queue.enqueue(CitySceneEntity(id: "\(islandID).tree.\(index)", sortKey: treeBox.centroidKey, box: treeBox,
                                          screenBounds: screen, projectedVisualBounds: screen, hitTarget: treeTarget)) { [self] ctx in
                var body = deckContext(ctx)
                CityVoxelStack.withHeroLightOriginOffset(offset, worldZ: slabZ) {
                    drawTree(context: &body, tree: local, sample: sample, lollipop: formal, band: band, wind: wind)
                }
            }
        }
        if hasFountain {
            let prop = propBox(fountain, CityScale.Prop.fountain)
            if visible.intersects(prop.projectedBounds) {
                queue.enqueue(CitySceneEntity(id: "\(islandID).fountain", sortKey: prop.centroidKey, box: prop)) { [self] ctx in
                    var body = deckContext(ctx)
                    if pose.powered {
                        drawCivicFountain(context: &body, sample: sample, time: time, cpuLoad: cpuLoad,
                                          heroOffset: offset, slabZ: slabZ)
                    } else {
                        CityVoxelStack.withHeroLightOriginOffset(offset, worldZ: slabZ) {
                            drawVoxel(context: &body, key: "prop.fountain.dry", at: IsoProjection.project(fountain.x, fountain.y)) {
                                CityVoxelProps.fountain(frame: 0, waterOn: false)
                            }
                        }
                    }
                }
            }
        }
        if hasRack {
            let prop = propBox(rack, CityScale.Prop.serverRack)
            if visible.intersects(prop.projectedBounds) {
                queue.enqueue(CitySceneEntity(id: "\(islandID).rack", sortKey: prop.centroidKey, box: prop)) { [self] ctx in
                    var body = deckContext(ctx)
                    CityVoxelStack.withHeroLightOriginOffset(offset, worldZ: slabZ) {
                        drawWorkshopRack(context: &body, x: rack.x, y: rack.y, load: cpuLoad, time: time)
                    }
                }
            }
        }
        let siloHeight = collapsed
            ? CityScale.world(CityVoxelRuins.shellTop(bottom: 0, eave: CityScale.texels(type.silo.h), stage: decay))
            : type.silo.roofH + (ownPennant ? 1.4 : 0)
        let silo = box(type.silo.footprint, height: siloHeight)
        if visible.intersects(silo.projectedBounds.insetBy(dx: -6, dy: -4)) {
            queue.enqueue(CitySceneEntity(id: "\(islandID).silo", sortKey: silo.centroidKey, box: silo,
                                          hitTarget: target, hitsProjectedBox: interactive)) { [self] ctx in
                var body = deckContext(ctx)
                CityVoxelStack.withHeroLightOriginOffset(offset, worldZ: slabZ) {
                    drawVoxelCivicSilo(context: &body, plot: plot, sample: sample, shadow: false)
                    if ownPennant {
                        let pivot = CityVoxelCivic.siloPivot(type)
                        let roof = CityWorldAnchor(x: pivot.x, y: pivot.y, z: type.silo.roofH - 0.12)
                        drawOwnPennant(context: &body, plot: plot, roof: roof, stalled: false)
                        hitSink?.recordRoofProp(.ownPennant, plotID: plot.id,
                                               at: .init(x: plot.x + roof.x, y: plot.y + roof.y, z: slabZ + roof.z))
                    }
                }
            }
        }
    }

    private func drawCivicFountain(context: inout GraphicsContext, sample: CityPalette.Sample,
                                   time: TimeInterval, cpuLoad: Double, heroOffset: CGPoint, slabZ: CGFloat) {
        let load = min(1, max(0, cpuLoad))
        let center = Self.civicFountainCenter
        let anchor = IsoProjection.project(center.x, center.y)
        CityVoxelStack.withHeroLightOriginOffset(heroOffset, worldZ: slabZ) {
            if load == 0 {
                drawVoxel(context: &context, key: "prop.fountain.dry", at: anchor) {
                    CityVoxelProps.fountain(frame: 0, waterOn: false)
                }
            } else {
                let frame = Self.fountainFrame(date: Date(timeIntervalSinceReferenceDate: time), speed: 0.35 + 2.15 * load,
                                               phase: 0, reduceMotion: reduceMotion)
                drawVoxelFountain(context: &context, at: anchor, surfaceZ: 0, frame: frame,
                                  sample: sample, pressure: Int((load * 2).rounded()))
            }
        }
    }

    private func drawWorkshopRack(context: inout GraphicsContext, x: CGFloat, y: CGFloat, load: Double, time: TimeInterval) {
        drawVoxel(context: &context, key: "prop.server-rack", at: IsoProjection.project(x, y)) {
            CityVoxelProps.serverRack()
        }
        let texels = CityVoxelStack.groundTexelsPerWorldUnit
        let pitch = IsoProjection.s / texels
        // LED coordinates share the rack's authored front face.
        for row in 0..<5 {
            let level = min(1, max(0, load * 5 - Double(row)))
            guard level > 0 else { break }
            let pulse = reduceMotion ? 0.86 : 0.75 + 0.25 * sin(time * (3.5 + 8 * load) + Double(row) * 2.7)
            let point = IsoProjection.project(x + 4 / texels, y + 11 / texels, CGFloat(6 + row * 5) / texels)
            let color = row == 1 ? CalmCityStyle.marigold.color : Color(red: 0.50, green: 1, blue: 0.83)
            let alpha = (0.3 + 0.7 * level) * pulse
            context.fill(Path(CGRect(x: point.x - pitch * 2, y: point.y - pitch * 1.2, width: pitch * 4, height: pitch * 2.4)),
                         with: .color(color.opacity(alpha * 0.24)))
            context.fill(Path(CGRect(x: point.x - pitch, y: point.y - pitch * 0.5, width: pitch * 2, height: pitch)),
                         with: .color(color.opacity(alpha)))
        }
    }

    /// Plot podium: the slab with its plaza surface, cobble flecks,
    /// building ground shadows, light pools, tree shadows, flowers and
    /// corner planters. Buildings and trees stand on it as separate items.
    func drawPlotSlab(
        context: inout GraphicsContext,
        plot: CityPlot,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        shadows: CitySurfaceShadows? = nil
    ) {
        let decay = power.stage(for: plot.id)
        if decay == .reclaimed {
            drawSuccession(context: &context, plot: plot, z: 0, stage: decay, sample: sample)
            var meadow = context
            meadow.clip(to: Self.surfacePath(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z: 0))
            let stage = densityStage(for: plot)
            for tree in plot.trees where CityDensity.isRevealed(tree.revealStage, at: stage) {
                shadowPainter(lighting).drawVoxelTreeShadow(context: &meadow, tree: tree, lollipop: false, z: 0)
            }
            return
        }
        let tier = ruinTier(for: plot)
        let ruined = tier?.dark == true || decay == .derelict
        let slabZ = CityScale.plotSlabHeight
        let w = CityScale.texels(plot.w)
        let d = CityScale.texels(plot.d)
        let h = CityScale.texels(slabZ)
        let detailed = band != .province && !ruined
        drawVoxel(context: &context, key: "plot.podium.\(w).\(d).\(h).\(ruined).\(detailed)",
                  at: IsoProjection.project(plot.x, plot.y), scale: 1, nearbyLights: false) {
            CityVoxelProps.plotPodium(width: w, depth: d, height: h, ruined: ruined, detailed: detailed)
        }
        let plazaTop = Self.surfacePath(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z: slabZ)
        if let tier, tier.dark, decay < .overgrown {
            drawRuinPodium(context: &context, plot: plot, z: slabZ, tier: tier, sample: sample)
        }
        drawSuccession(context: &context, plot: plot, z: slabZ, stage: decay, sample: sample)
        // Same pavilion set at every zoom band: culling to the tallest at
        // province made buildings visibly pop out of existence on zoom-out.
        // Density stages reveal extras beyond the baseline silhouette.
        let stage = densityStage(for: plot)
        let pavilions = visiblePavilions(for: plot)
        let casters = pavilions.prefix(CityRenderPolicies.shadowCasterCount(buildingCount: pavilions.count, band: band))
        var receiver = context
        receiver.clip(to: plazaTop)
        let caster = shadowPainter(lighting)
        let surface = LightReceiver(footprint: CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d),
                                    elevation: slabZ, material: .podium)
        func cast(_ ctx: inout GraphicsContext) {
            shadows?.drawPodium(plot, in: &ctx)
            for building in casters where shadows?.isRising(building, on: plot) != true {
                let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: stage)
                caster.drawVoxelPavilion(context: &ctx, plot: plot, building: building, pavilion: pavilion)
            }
            for tree in plot.trees where CityDensity.isRevealed(tree.revealStage, at: stage) {
                caster.drawVoxelTreeShadow(context: &ctx, tree: tree, lollipop: false, z: slabZ)
            }
        }
        if let voxelFrame { voxelFrame.drawPools(context: &receiver, receiver: surface, shadows: cast) }
        else { cast(&receiver) }
    }

    /// Street grade is a distinct receiver, not a longer decal on the
    /// plaza. Include offscreen plots whose cast can still enter the view.
    func drawPlotStreetShadows(context: GraphicsContext, plan: CityRenderPlan, sample: CityPalette.Sample,
                               lighting: CityLighting.Sample, band: ZoomBand,
                               construction: [String: CityWorldSimulation.DensityTransition], date: Date) {
        guard lighting.shadowOpacity > 0 else { return }
        let slabZ = CityScale.plotSlabHeight
        let reach = Self.pavementCastAnchor(.zero, height: Self.maxBuildingWorldHeight + slabZ + 4,
                                            geometry: lighting.geometryKey)
        let casterRect = plan.visibleRect.union(plan.visibleRect.offsetBy(dx: -reach.x, dy: -reach.y))
            .insetBy(dx: -3, dy: -3)
        // Leave a pixel of conservative coverage for fractional viewport transforms.
        let streetRect = plan.visibleRect.insetBy(dx: -1, dy: -1)
        var street = context
        var pads = Path()
        for plot in plan.visiblePlots where !plot.isCivic && power.stage(for: plot.id) != .reclaimed {
            pads.addPath(Self.surfacePath(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z: 0))
        }
        if !pads.isEmpty { street.clip(to: pads, options: .inverse) }
        let caster = shadowPainter(lighting)
        for plot in scape.sortedPlots where !plot.isCivic
            && staticPaths.renderBoundsByPlotID[plot.id, default: .null].intersects(casterRect) {
            let decay = power.stage(for: plot.id)
            guard decay != .reclaimed else { continue }
            let stage = densityStage(for: plot)
            var rising: [BuildingSpec] = []
            if decay == .maintained, ruinTier(for: plot) == nil, let transition = construction[plot.id], date >= transition.start {
                let items = Self.constructionRising(plot: plot, transition: transition)
                let progress = Self.constructionProgress(transition, at: date)
                for (slot, item) in items.enumerated() {
                    let eased = Self.constructionEase(progress: progress, slot: slot, count: items.count)
                    let opacity = reduceMotion ? Double(eased) : 1
                    guard let pavilion = risingVoxelPavilion(item, on: plot, transition: transition, eased: eased, sample: sample)
                    else { continue }
                    var layer = street
                    layer.opacity *= opacity
                    caster.drawPavilionCast(context: &layer, plot: plot, building: item.building,
                                            pavilion: pavilion, lighting: lighting, streetRect: streetRect)
                    rising.append(item.building)
                }
            }
            let pavilions = visiblePavilions(for: plot)
            let limit = CityRenderPolicies.shadowCasterCount(buildingCount: pavilions.count, band: band)
            for building in pavilions.prefix(limit) where !rising.contains(building) {
                let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: stage)
                caster.drawPavilionCast(context: &street, plot: plot, building: building,
                                        pavilion: pavilion, lighting: lighting, streetRect: streetRect)
            }
        }
    }

    func drawPlotBuilding(
        context parent: inout GraphicsContext,
        plot: CityPlot,
        building: BuildingSpec,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        wind: TreeWind? = nil,
        hitSink: CitySceneHitSink? = nil
    ) {
        let decay = power.stage(for: plot.id)
        guard decay != .reclaimed else { return }
        var context = parent
        let stage = densityStage(for: plot)
        let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: stage)
        drawVoxelPavilion(context: &context, plot: plot, building: building, pavilion: pavilion,
                          hitSink: band == .province ? nil : hitSink)
        if band != .province, pavilion.telemetryRoof,
           let block = telemetry?[plot.id],
           block.vramFraction != nil || block.isOwn || block.freeingSoonSeconds != nil {
            drawTelemetryRoof(context: &context, plot: plot, building: building, pavilion: pavilion,
                              block: block, hitSink: hitSink)
        }
        if let tier = pavilion.activity.ruin {
            if shadowLighting == nil, decay == .maintained {
                let design = pavilion.design
                let origin = CityVoxelBuildings.origin(plot: plot, building: building)
                let wind = voxelFrame?.mood.wind ?? 0
                if tier == .abandoned {
                    let span = pavilion.complete ? design.top(building: building)
                        : CityVoxelBuildings.stalledRoof(design, building: building, height: pavilion.height)
                    drawRuinRibbon(context: &context, x: origin.x + CityScale.world(span.x + span.w / 5),
                                   y: origin.y + CityScale.world(span.y + span.d + 5),
                                   z: CityScale.world(span.z - 4), sample: sample, wind: wind)
                } else {
                    let local = tier == .collapsed
                        ? CityVoxelBuildings.collapse(design: design, height: pavilion.height).ashMouth
                        : CityVoxelBuildings.warningVent(
                            design: design, building: building, height: pavilion.height, complete: pavilion.complete,
                            layout: pavilion.complete ? voxelRoofLayout(plot: plot, building: building, pavilion: pavilion) : nil)
                    let mouth = IsoProjection.project(origin.x + CityScale.world(local.x),
                                                      origin.y + CityScale.world(local.y), CityScale.world(local.z))
                    drawRuinAsh(context: &context, at: mouth, seed: design.seed, sample: sample,
                                time: ruinTime, wind: wind, tier: tier)
                }
            }
        } else if pavilion.complete && pavilion.activity.state != .drained && !power.brownout(plot.id) {
            drawVoxelPavilionActivity(context: &context, plot: plot, building: building, pavilion: pavilion, sample: sample)
        }
        if decay == .maintained, let site = pavilion.scaffold,
           !voxelPavilionIsRising(plot: plot, building: building, date: wind?.date) {
            drawVoxelScaffold(context: &context, plot: plot, building: building, site: site)
        }
    }

    struct PavilionSlot: Hashable {
        let plotID: String
        let index, stage: Int
    }

    struct VoxelPavilion {
        let design: CityVoxelBuildings.Design
        let activity: CityVoxelBuildings.Activity
        let height: Int
        let complete: Bool
        var plan: BuildingPlan?
        var era: CityRuntimeEra = .idle
        var telemetryRoof = false

        var scaffold: CityVoxelBuildings.Scaffold? {
            guard activity.ruin == nil, activity.decay == .maintained else { return nil }
            return CityVoxelBuildings.scaffold(for: design, state: activity.state, height: height, complete: complete, era: era)
        }

        var separateFittings: Bool { complete && activity.ruin == nil && activity.decay == .maintained }

        func silhouetteKey(plotID: String) -> String {
            let damage = activity.ruin?.rawValue ?? -1
            let phase = activity.state == .building && !complete ? "rising" : activity.state == .unknown ? "unknown" : "settled"
            return "pavilion:\(plotID):\(design.slot):\(design.district.rawValue):\(design.w)x\(design.d)x\(height):\(complete):\(phase):r\(damage):d\(activity.decay.rawValue):\(plan?.pavilion?.tierKey ?? "")"
        }

        func key(plotID: String) -> String { "\(silhouetteKey(plotID: plotID)):paint\(design.facade)" }

        /// Only the detachable kit changes shape as a plot matures.
        func fittingsKey(plotID: String) -> String {
            "\(key(plotID: plotID)):kit:\(era.rawValue):\(telemetryRoof):\(activity.state == .building)"
        }

        func stack(building: BuildingSpec, layout: CityVoxelBuildings.RoofLayout? = nil,
                   layer: CityVoxelBuildings.Layer = .combined) -> CityVoxelStack {
            CityVoxelBuildings.stack(design: design, building: building, activity: activity, height: height,
                                     complete: complete, era: era, layout: layout, masonry: plan?.pavilion, layer: layer)
        }
    }

    /// The plot's visible runtime era in the current voxel frame.
    func runtimeEra(for plot: CityPlot) -> CityRuntimeEra {
        voxelFrame?.runtimeEras[plot.id] ?? .idle
    }

    private func voxelRoofLayout(plot: CityPlot, building: BuildingSpec, pavilion: VoxelPavilion) -> CityVoxelBuildings.RoofLayout {
        let key = PavilionSlot(plotID: plot.id, index: pavilion.design.slot, stage: densityStage(for: plot))
        if let layout = voxelFrame?.pavilionRoofs[key] { return layout }
        let layout = CityVoxelBuildings.roofLayout(design: pavilion.design, building: building,
                                                   activity: pavilion.activity, era: pavilion.era,
                                                   telemetry: pavilion.telemetryRoof)
        voxelFrame?.pavilionRoofs[key] = layout
        return layout
    }

    private func pavilionStack(plot: CityPlot, building: BuildingSpec, pavilion: VoxelPavilion) -> CityVoxelStack {
        let layout = !pavilion.separateFittings && pavilion.complete && pavilion.activity.ruin != .collapsed
            && pavilion.activity.decay < .derelict
            ? voxelRoofLayout(plot: plot, building: building, pavilion: pavilion) : nil
        return pavilion.stack(building: building, layout: layout, layer: pavilion.separateFittings ? .shell : .combined)
    }

    private func voxelPavilion(for plot: CityPlot, building: BuildingSpec, sample: CityPalette.Sample, stage: Int) -> VoxelPavilion {
        let slot = pavilionSlot(for: plot, building: building)
        // Lighting, podium shadows and wall stamps must resolve the same
        // design and activity. A rising plot may also need the target stage.
        let key = PavilionSlot(plotID: plot.id, index: slot, stage: stage)
        if let pavilion = voxelFrame?.pavilions[key] { return pavilion }
        let result = makePavilion(plot: plot, building: building, slot: slot, sample: sample, stage: stage)
        voxelFrame?.pavilions[key] = result
        return result
    }

    private func makePavilion(plot: CityPlot, building: BuildingSpec, slot: Int,
                              sample: CityPalette.Sample, stage: Int) -> VoxelPavilion {
        let id = BuildingID(plotID: plot.id, slot: slot)
        let current = buildingPlans[id]
        let plan = current?.index?.stage == stage ? current : nil
        let decay = power.stage(for: plot.id)
        let design = plan?.pavilion?.design ?? CityVoxelBuildings.Design(plot: plot, building: building, slot: slot,
                                                                          construction: decay == .maintained)
        let tiers = max(1, building.tiers.count)
        let visible = plan?.pavilion?.tiers.count ?? CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tiers, stage: stage)
        let complete = visible >= tiers
        let fraction = !complete && building.tiers.indices.contains(visible - 1) ? building.tiers[visible - 1].f1 : 1
        let height = plan?.pavilion?.height ?? Int((CGFloat(design.height) * fraction).rounded())
        let windowLight = CityWindowLight(darkness: sample.night)
        if let tier = ruinTier(for: plot) {
            let warning = tier == .quarantined ? ruinWarning(for: plot) : 0
            let warningMask = RoomEmissionMask(plan: nil, occupied: [], powered: warning > 0 && !power.brownout(plot.id),
                                               light: windowLight, material: .init(warning: warning))
            let activity = CityVoxelBuildings.Activity(state: tier.dark ? .drained : .free, heat: 0, owner: false,
                                                       ruin: tier, decay: decay, warning: warning,
                                                       windowLight: windowLight, emission: warningMask)
            return VoxelPavilion(design: design, activity: activity, height: height, complete: complete, plan: plan)
        }
        if decay != .maintained {
            let activity = CityVoxelBuildings.Activity(state: .free, heat: 0, owner: false, decay: decay)
            return VoxelPavilion(design: design, activity: activity, height: height, complete: complete, plan: plan)
        }
        let mood = voxelFrame?.mood.nodesByPlotID[plot.id]
        let state = CalmCityStyle.buildingState(for: plot)
        let assignedState = plan?.pavilion?.state ?? Self.voxelPavilionState(plot: plot, slot: slot, state: state)
        let brownout = power.brownout(plot.id)
        // Preserve the actual worksite during an outage; only its operation
        // and the allocated rooms go dark.
        let pavilionState: CityVoxelBuildings.State = brownout && assignedState == .allocated ? .free : assignedState
        let allocated = state == .allocated && !brownout
        let stalled = allocated && telemetry?[plot.id]?.isStalled == true
        let utilization = allocated && !stalled ? (mood?.utilization ?? 0) : 0
        let heat = min(4, max(0, Int((utilization * 4).rounded())))
        let ownsJob = telemetry?[plot.id]?.isOwn == true
        let owner = allocated && !stalled && complete && ownsJob && building == completedChimneyHost(for: plot)
        let powered = !brownout && (pavilionState == .free || pavilionState == .allocated)
        let mask = RoomEmissionMask(plan: plan, occupied: occupiedRooms, powered: powered, light: windowLight,
                                    material: .init(heat: heat, stalled: stalled, owner: owner, running: allocated))
        let activity = CityVoxelBuildings.Activity(state: pavilionState, heat: heat, owner: owner,
                                                   isStalled: stalled, windowLight: windowLight, emission: mask)
        let host = complete && building == eraHost(for: plot)
        let era = complete ? CityVoxelBuildings.layerEra(runtimeEra(for: plot), host: host) : .idle
        return VoxelPavilion(design: design, activity: activity, height: height, complete: complete,
                             plan: plan, era: era, telemetryRoof: host)
    }

    nonisolated static func voxelPavilionState(plot: CityPlot, slot: Int, state: CalmCityStyle.BuildingState) -> CityVoxelBuildings.State {
        switch state {
        case .allocated, .free:
            if slot == 0 && plot.node.jobs.contains(where: {
                $0.state == "CONFIGURING" || $0.state == "STARTING"
            }) { return .building }
            return state == .allocated ? .allocated : .free
        case .drained: return .drained
        case .unknown: return .unknown
        }
    }

    private func risingVoxelPavilion(
        _ item: RisingBuilding, on plot: CityPlot, transition: CityWorldSimulation.DensityTransition,
        eased: CGFloat, sample: CityPalette.Sample
    ) -> VoxelPavilion? {
        guard eased > 0.001 else { return nil }
        if eased >= 0.995 {
            return voxelPavilion(for: plot, building: item.building, sample: sample, stage: transition.toStage)
        }
        // Stage the shell in eight discrete lifts without rerasterizing it
        // on every tick; its work lift and crew still animate continuously.
        let step = reduceMotion ? 8 : Int((eased * 8).rounded(.up))
        let level = item.from + (item.to - item.from) * CGFloat(step) / 8
        return VoxelPavilion(
            design: .init(plot: plot, building: item.building, slot: pavilionSlot(for: plot, building: item.building)),
            activity: .init(state: .building, heat: 0, owner: false, windowLight: .init(darkness: 0)),
            height: CityVoxelBuildings.units(level), complete: false
        )
    }

    private func voxelPavilionIsRising(plot: CityPlot, building: BuildingSpec, date: Date?) -> Bool {
        guard power.stage(for: plot.id) == .maintained, ruinTier(for: plot) == nil,
              let date, let transition = voxelFrame?.construction[plot.id] else { return false }
        let rising = Self.constructionRising(plot: plot, transition: transition)
        guard let slot = rising.firstIndex(where: { $0.building == building }) else { return false }
        let progress = Self.constructionProgress(transition, at: date)
        return Self.constructionEase(progress: progress, slot: slot, count: rising.count) > 0.001
    }

    func voxelBuildingLights(for plot: CityPlot, building: BuildingSpec, sample: CityPalette.Sample, date: Date) -> [CityPixelLight] {
        let field = voxelFrame
        guard !power.brownout(plot.id),
              CityWindowLight(darkness: sample.night).isOn || field?.policy.scaffoldWorkLampsOn == true else { return [] }
        let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: densityStage(for: plot))
        let layout = pavilion.complete && pavilion.activity.windowLight.isOn && (pavilion.activity.owner || pavilion.era == .citadel)
            ? voxelRoofLayout(plot: plot, building: building, pavilion: pavilion) : nil
        var lights = pavilion.activity.state == .building ? [] :
            CityVoxelBuildings.lights(pavilion.design, building: building, activity: pavilion.activity,
                                      night: sample.night, era: pavilion.era, layout: layout,
                                      plan: pavilion.plan, complete: pavilion.complete)
        if let field, field.policy.scaffoldWorkLampsOn, let site = pavilion.scaffold,
           !voxelPavilionIsRising(plot: plot, building: building, date: date),
           let light = Self.scaffoldWorkLight(for: site, policy: field.policy) {
            lights.append(light)
        }
        return lights
    }

    func gatherRisingScaffoldLights(into field: CityVoxelFrame, plot: CityPlot, date: Date) {
        guard field.policy.scaffoldWorkLampsOn, !power.brownout(plot.id), ruinTier(for: plot) == nil,
              let transition = field.construction[plot.id] else { return }
        let rising = Self.constructionRising(plot: plot, transition: transition)
        let progress = Self.constructionProgress(transition, at: date)
        for (slot, item) in rising.enumerated() {
            let eased = Self.constructionEase(progress: progress, slot: slot, count: rising.count)
            guard let site = risingVoxelPavilion(item, on: plot, transition: transition, eased: eased, sample: field.sample)?.scaffold,
                  let light = Self.scaffoldWorkLight(for: site, policy: field.policy) else { continue }
            let origin = CityVoxelBuildings.origin(plot: plot, building: item.building)
            let density = Float(CityVoxelBuildings.texels)
            let offset = SIMD3(Float(origin.x), Float(origin.y), 0) * density
            field.add(CityPixelLight(position: offset + light.position, color: light.color,
                                     radius: light.radius, intensity: light.intensity))
        }
    }

    func voxelBuildingVisualBounds(plot: CityPlot, building: BuildingSpec) -> CGRect {
        let pavilion = voxelPavilion(for: plot, building: building, sample: voxelFrame?.sample ?? CityPalette.sample(t: 0.5),
                                     stage: densityStage(for: plot))
        let collapsed = pavilion.activity.ruin == .collapsed || pavilion.activity.decay == .derelict
        let top = collapsed ? CityVoxelBuildings.collapseTop(height: pavilion.height, stage: pavilion.activity.decay) : nil
        return CityVoxelBuildings.visualBounds(at: CityVoxelBuildings.origin(plot: plot, building: building),
                                               design: pavilion.design, building: building,
                                               height: pavilion.height, complete: pavilion.complete,
                                               scaffold: pavilion.scaffold != nil,
                                               drained: pavilion.activity.ruin?.dark == true, era: pavilion.era,
                                               shellTop: top)
    }

    func pavilionShellTop(plot: CityPlot, building: BuildingSpec) -> CGFloat? {
        let decay = power.stage(for: plot.id)
        guard decay == .derelict || ruinTier(for: plot) == .collapsed else { return nil }
        let h = voxelPavilion(for: plot, building: building, sample: voxelFrame?.sample ?? CityPalette.sample(t: 0.5),
                              stage: densityStage(for: plot)).height
        return CityScale.world(CityVoxelBuildings.collapseTop(height: h, stage: decay))
    }

    private func drawPavilionCast(context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec,
                                  pavilion: VoxelPavilion, lighting: CityLighting.Sample, streetRect: CGRect? = nil) {
        guard lighting.shadowOpacity > 0 else { return }
        let origin = CityVoxelBuildings.origin(plot: plot, building: building)
        let point = IsoProjection.project(origin.x, origin.y)
        let anchor = streetRect != nil
            ? Self.pavementCastAnchor(point, height: CityScale.plotSlabHeight, geometry: lighting.geometryKey)
            : IsoProjection.project(origin.x, origin.y, CityScale.plotSlabHeight)
        var cast = context
        cast.opacity *= lighting.shadowOpacity
        // A cast spans two receivers. Sample its broad silhouette at half
        // density; keep the contact line and masonry at native resolution.
        drawVoxelShadow(context: &cast, key: pavilion.silhouetteKey(plotID: plot.id), at: anchor, layer: .opaqueCast,
                        minimumStride: 2, modelKey: pavilion.key(plotID: plot.id), visibleRect: streetRect) {
            pavilionStack(plot: plot, building: building, pavilion: pavilion)
        }
    }

    private func drawVoxelPavilion(context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec,
                                   pavilion: VoxelPavilion, hitSink: CitySceneHitSink? = nil) {
        let anchor = CityVoxelBuildings.origin(plot: plot, building: building)
        let point = IsoProjection.project(anchor.x, anchor.y)
        let key = pavilion.key(plotID: plot.id)
        if let lighting = shadowLighting {
            drawPavilionCast(context: &context, plot: plot, building: building,
                             pavilion: pavilion, lighting: lighting)
            drawVoxelShadow(context: &context, key: pavilion.silhouetteKey(plotID: plot.id),
                            at: IsoProjection.project(anchor.x, anchor.y, CityScale.plotSlabHeight), layer: .contact, modelKey: key) {
                pavilionStack(plot: plot, building: building, pavilion: pavilion)
            }
        } else {
            // The pavilion includes its podium datum in its model Z, as do its lights.
            let center = IsoProjection.project(anchor.x + building.bw / 2, anchor.y + building.bd / 2)
            let emission = pavilion.activity.emission
            func hit(for id: String) -> CitySceneEntity? {
                hitSink.map { _ in
                    CitySceneEntity(id: id, anchor: .init(x: anchor.x, y: anchor.y, z: 0),
                                    sortKey: IsoProjection.sortKey(x: anchor.x, y: anchor.y), hitTarget: .plot(plot.id))
                }
            }
            drawVoxel(context: &context, key: key, at: point, lightCenter: center,
                      emission: pavilion.separateFittings ? emission.glazingOnly : emission,
                      hitSink: hitSink, hit: hit(for: key)) {
                pavilionStack(plot: plot, building: building, pavilion: pavilion)
            }
            if pavilion.separateFittings {
                let fittings = pavilion.fittingsKey(plotID: plot.id)
                drawVoxel(context: &context, key: fittings, at: point, lightCenter: center,
                          emission: emission.hardwareOnly, hitSink: hitSink, hit: hit(for: fittings)) {
                    let layout = voxelRoofLayout(plot: plot, building: building, pavilion: pavilion)
                    return pavilion.stack(building: building, layout: layout, layer: .fittings)
                }
            }
        }
        guard let field = voxelFrame, pavilion.complete, pavilion.activity.ruin == nil, pavilion.activity.decay == .maintained,
              building.fixtures.contains(where: { if case .radarDish = $0 { true } else { false } }) else { return }
        let layout = voxelRoofLayout(plot: plot, building: building, pavilion: pavilion)
        for mount in layout.mounts where mount.kind == .radar {
            let point = mount.point
            let x = anchor.x + CityScale.world(point.x), y = anchor.y + CityScale.world(point.y)
            let height = point.z + CityVoxelBuildings.radarPedestalHeight
            let z = CityScale.world(height)
            let socket = IsoProjection.project(x, y, z)
            let powerless = power.brownout(plot.id) || telemetry?[plot.id]?.isStalled == true
            let heading: CGFloat
            if !powerless, let focal = field.directives.focalGroundPoint {
                heading = atan2(focal.y - y, focal.x - x)
            } else {
                let rotation = powerless || reduceMotion ? 0 : field.time.truncatingRemainder(dividingBy: 9) / 9
                heading = 2 * .pi * (CGFloat(rotation) + CGFloat(pavilion.design.seed % 17) / 17)
            }
            let angle = CityVoxelStack.angleStep(heading: heading)
            let key = "roof.radar.head"
            if shadowLighting != nil {
                drawVoxelShadow(context: &context, key: key, at: IsoProjection.project(x, y, CityScale.plotSlabHeight),
                                angle: angle, elevation: height - CityScale.plotSlabHeightTexels, build: CityVoxelBuildings.radarHead)
            } else {
                drawVoxel(context: &context, key: key, at: socket, angle: angle, surfaceZ: z, build: CityVoxelBuildings.radarHead)
            }
        }
    }

    struct ScaffoldLift: Equatable, Sendable {
        let deck: CGRect
        let deckTexels: Int
        let cableHeight: Int
        let angle: Int

        var width: Int { CityScale.texels(angle == 0 ? deck.width : deck.height) }
        var depth: Int { CityScale.texels(angle == 0 ? deck.height : deck.width) }
        var shaft: SIMD2<Int> { SIMD2(CityScale.texels(deck.midX), CityScale.texels(deck.midY)) }

        var top: CGFloat { CityScale.world(CityScale.plotSlabHeightTexels + deckTexels) }
        var foot: CityWorldAnchor { CityWorldAnchor(x: deck.midX, y: deck.midY, z: top) }
    }

    struct ScaffoldWorkerPlacement: Equatable {
        let foot: CityWorldAnchor
        let seed: Int
        let onLift: Bool
    }

    nonisolated static func scaffoldLift(
        for site: CityVoxelBuildings.Scaffold, origin: CGPoint, time: TimeInterval, reduceMotion: Bool,
        working: Bool = true
    ) -> ScaffoldLift? {
        guard site.hasLift else { return nil }
        let phase = Double(site.design.seed % 251) / 251 * 2 * .pi
        let travel = !working ? 0 : reduceMotion ? 0.42 : 0.5 - 0.5 * cos(time * 1.4 + phase)
        // The atom of motion is a ground texel. The floor, cab and rigging
        // share that same discrete height, so no gaps open at the cap beam.
        let low = 4
        let deckTexels = low + Int((travel * Double(site.workDeckTop - low)).rounded())
        return ScaffoldLift(
            deck: site.worldRect(origin: origin, site.liftX, site.deckY, site.liftWidth, site.liftDepth),
            deckTexels: deckTexels, cableHeight: site.hoistBeamBottom - deckTexels,
            angle: site.design.scaffoldFace.alongX ? 0 : 4
        )
    }

    nonisolated static func scaffoldWorkerPlacements(
        for site: CityVoxelBuildings.Scaffold?, origin: CGPoint, lift: ScaffoldLift?
    ) -> [ScaffoldWorkerPlacement] {
        guard let site else { return [] }
        let seed = Int(site.design.seed)
        let z = CityScale.world(CityScale.plotSlabHeightTexels + site.workDeckTop)
        func deckWorker(at fraction: Int, seed: Int) -> ScaffoldWorkerPlacement {
            let point = site.worldPoint(origin: origin, site.deckX + site.deckWidth * fraction / 100, site.workerY)
            return ScaffoldWorkerPlacement(foot: CityWorldAnchor(x: point.x, y: point.y, z: z), seed: seed, onLift: false)
        }
        let twoWorkers = seed & 1 == 0 && site.deckWidth >= 48
        // The crew ledger fills requests in order. Staff the moving platform
        // first, even if this site can spare only one person.
        var workers: [ScaffoldWorkerPlacement] = []
        workers.reserveCapacity((twoWorkers ? 2 : 1) + (lift == nil ? 0 : 1))
        if let lift { workers.append(ScaffoldWorkerPlacement(foot: lift.foot, seed: seed + 13, onLift: true)) }
        workers.append(deckWorker(at: twoWorkers ? 27 : 50, seed: seed))
        if twoWorkers { workers.append(deckWorker(at: 73, seed: seed + 7)) }
        return workers
    }

    nonisolated static func scaffoldWorkLight(
        for site: CityVoxelBuildings.Scaffold, policy: CityWorldPolicy, brownout: Bool = false
    ) -> CityPixelLight? {
        guard policy.scaffoldWorkLampsOn, !brownout else { return nil }
        let p = site.lamp
        let point = site.localPoint(p.x, p.y + 1)
        return CityPixelLight(position: SIMD3(Float(point.x), Float(point.y), Float(CityScale.plotSlabHeightTexels + p.z)),
                              color: 0xffbe73, radius: Float(CityScale.groundTexelsPerWorldUnit) * 1.65, intensity: 1.05)
    }

    private func drawVoxelScaffold(
        context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec, site: CityVoxelBuildings.Scaffold
    ) {
        guard shadowLighting == nil, let field = voxelFrame else { return }
        let origin = CityVoxelBuildings.origin(plot: plot, building: building)
        let lamp = site.lamp
        let lampZ = CityScale.world(CityScale.plotSlabHeightTexels + lamp.z)
        let point = site.worldPoint(origin: origin, lamp.x, lamp.y)
        let lampFoot = IsoProjection.project(point.x, point.y, lampZ)
        let lampAngle: Int = switch site.design.scaffoldFace {
        case .front: 0
        case .right: 12
        case .back: 8
        case .left: 4
        }
        let brownout = power.brownout(plot.id)
        let lit = field.policy.scaffoldWorkLampsOn && !brownout
        drawVoxel(context: &context, key: lit ? "scaffold:lamp-lit" : "scaffold:lamp",
                  at: lampFoot, angle: lampAngle, surfaceZ: lampZ) {
            var stack = CityVoxelStack()
            stack.box(-3, -2, -3, 6, 3, 6, 0x53535b, material: .metal)
            stack.box(-2, 1, -2, 4, 1, 4, lit ? 0xffd18b : 0x9b8e75, material: .glass, emission: lit ? 255 : 0)
            return stack
        }

        // Use the rider's published position, not an independently sampled
        // animation clock. An unstaffed cab stays at the bottom landing.
        if let parked = Self.scaffoldLift(for: site, origin: origin, time: 0, reduceMotion: true, working: false) {
            let occupied = field.occupiedHoists[parked.shaft]
            let lift = occupied ?? parked
            let foot = lift.foot
            let height = lift.cableHeight - CityVoxelProps.hoistHeadroom
            if height > 0 {
                let z = foot.z + CityScale.world(CityVoxelProps.hoistHeadroom)
                drawVoxel(context: &context, key: "scaffold:cables:\(lift.width):\(height)",
                          at: IsoProjection.project(foot.x, foot.y, z), angle: lift.angle, surfaceZ: z) {
                    CityVoxelProps.scaffoldCables(width: lift.width, height: height)
                }
            }
            if occupied == nil {
                drawScaffoldCradle(context: &context, lift: lift, rider: nil)
            }
        }
    }

    func drawScaffoldCradle(context: inout GraphicsContext, lift: ScaffoldLift, rider: CityVoxelActors?) {
        let foot = lift.foot
        let key = "scaffold:cradle:\(lift.width):\(lift.depth):\(rider?.key ?? "empty")"
        drawVoxel(context: &context, key: key, at: IsoProjection.project(foot.x, foot.y, foot.z),
                  angle: lift.angle, surfaceZ: foot.z) {
            CityVoxelProps.scaffoldCradle(width: lift.width, depth: lift.depth, rider: rider?.build())
        }
    }

    /// Composite these onto the host roof in its own world-depth item. The
    /// pavilion's conservative solid envelope extends above its sloped roof,
    /// so sorting these as separate props could hide a gauge behind its host.
    private func drawTelemetryRoof(context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec,
                                   pavilion: VoxelPavilion, block: CityTelemetryDirectives.Plot, hitSink: CitySceneHitSink?) {
        guard shadowLighting == nil, let voxelFrame else { return }
        let mounts = voxelRoofLayout(plot: plot, building: building, pavilion: pavilion)
        let origin = CityVoxelBuildings.origin(plot: plot, building: building)
        let time = voxelFrame.time
        let seed = Double(Self.byteHash(plot.id) & 31) / 8
        func anchor(for kind: CityVoxelBuildings.RoofLayout.Kind) -> CityWorldAnchor? {
            guard let point = mounts.point(for: kind) else { return nil }
            return CityWorldAnchor(x: origin.x + CityScale.world(point.x), y: origin.y + CityScale.world(point.y),
                                   z: CityScale.world(point.z))
        }
        func stamp(_ anchor: CityWorldAnchor, _ key: String, _ build: () -> CityVoxelStack) {
            drawVoxel(context: &context, key: key, at: IsoProjection.project(anchor.x, anchor.y, anchor.z),
                      surfaceZ: anchor.z, nearbyLights: false, build: build)
        }
        if block.freeingSoonSeconds != nil, let beacon = anchor(for: .beacon) {
            let glow: UInt8 = reduceMotion || sin(time * 4 + seed) > -0.2 ? 235 : 145
            stamp(beacon, "telemetry.beacon.\(glow)") { CityVoxelProps.releaseBeacon(emission: glow) }
            hitSink?.recordRoofProp(.releaseBeacon, plotID: plot.id, at: beacon)
        }
        if let fraction = block.vramFraction, let pressure = block.vramBand, let tank = anchor(for: .tank) {
            let level = Int((fraction * 12).rounded())
            let pulse = reduceMotion ? 3 : Int((1.5 + 1.5 * sin(time * 5 + seed)).rounded())
            let (pigment, emission): (UInt32, UInt8) = switch pressure {
            case .normal: (0x399ED5, 154)
            case .warm: (0xECA63B, 178)
            case .critical: (0xE83257, UInt8(105 + 39 * pulse))
            }
            stamp(tank, "telemetry.vram.\(level).\(pigment).\(emission)") {
                CityVoxelProps.vramTank(level: level, pigment: pigment, emission: emission)
            }
            hitSink?.recordRoofProp(.vramTank, plotID: plot.id, at: tank)
        }
        if block.isOwn, let pennant = anchor(for: .pennant) {
            drawOwnPennant(context: &context, plot: plot, roof: pennant, stalled: block.isStalled)
            hitSink?.recordRoofProp(.ownPennant, plotID: plot.id, at: pennant)
        }
    }

    private func drawOwnPennant(context: inout GraphicsContext, plot: CityPlot, roof: CityWorldAnchor, stalled: Bool) {
        guard let voxelFrame else { return }
        let seed = Double(Self.byteHash(plot.id) & 31) / 8
        let waveTime = voxelFrame.time * (3.5 + voxelFrame.mood.wind * 2) + seed
        let wave = reduceMotion || stalled ? 0 : Int(floor(waveTime)) & 7
        drawVoxel(context: &context, key: "telemetry.own-pennant.\(wave)",
                  at: IsoProjection.project(roof.x, roof.y, roof.z), surfaceZ: roof.z, nearbyLights: false) {
            CityVoxelProps.ownJobPennant(phase: wave)
        }
    }

    private func drawVoxelPavilionActivity(
        context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec, pavilion: VoxelPavilion, sample: CityPalette.Sample
    ) {
        let design = pavilion.design
        let activity = pavilion.activity
        let origin = CityVoxelBuildings.origin(plot: plot, building: building)
        let texels = CityVoxelBuildings.texels
        let seed = Double(design.seed % 251) / 251
        let time = reduceMotion ? 0 : voxelFrame?.time ?? 0
        if voxelFrame?.rasterStride != 6 {
            drawPavilionDiodes(context: &context, plot: plot, pavilion: pavilion, building: building, origin: origin,
                               sample: sample, time: time, seed: seed)
        }
        guard !activity.isStalled, activity.emission.material.running, design.slot == 0 || activity.heat >= 3,
              let vent = voxelRoofLayout(plot: plot, building: building, pavilion: pavilion).point(for: .chimney)
        else { return }
        let mouth = IsoProjection.project(origin.x + CGFloat(vent.x) / texels,
                                          origin.y + CGFloat(vent.y) / texels, CGFloat(vent.z) / texels)
        CityWeatherFX.drawChimneyExhaust(context: &context, at: mouth, time: time + 4 * seed,
                                       wind: voxelFrame?.mood.wind ?? 0, heat: activity.heat,
                                       sample: sample, reduceMotion: reduceMotion)
    }

    private func drawPavilionDiodes(context: inout GraphicsContext, plot: CityPlot, pavilion: VoxelPavilion, building: BuildingSpec,
                                    origin: CGPoint, sample: CityPalette.Sample, time: TimeInterval,
                                    seed: Double) {
        let texels = CityVoxelBuildings.texels, pixel = IsoProjection.s / texels
        let design = pavilion.design, activity = pavilion.activity
        let phase = time * (activity.state == .allocated ? 4.0 + Double(activity.heat) * 1.15 : 2.5) + seed * 11
        let lit = activity.isStalled ? 0.42 : reduceMotion ? 0.72 : 0.48 + 0.44 * sin(phase)
        let sign = IsoProjection.project(
            origin.x + CGFloat(design.diodeX) / texels,
            origin.y + CGFloat(design.d + 10) / texels,
            CGFloat(design.diodeZ) / texels
        )
        let diode: Color? = switch activity.state {
        case .free: Color(red: 0.53, green: 0.94, blue: 0.69)
        case .allocated:
            activity.isStalled ? Color(red: 0.67, green: 0.80, blue: 0.86)
                : Color(red: 1, green: 0.77 - Double(activity.heat) * 0.06, blue: 0.30)
        case .building: Color(red: 1, green: 0.79, blue: 0.36)
        case .drained, .unknown: nil
        }
        if let diode {
            context.fill(Path(CGRect(x: sign.x - 3 * pixel, y: sign.y - 2 * pixel, width: 6 * pixel, height: 4 * pixel)),
                         with: .color(diode.opacity(max(0.28, lit) * (0.82 + sample.night * 0.18))))
        }

        guard activity.state == .allocated, !activity.isStalled else { return }
        let layout = voxelRoofLayout(plot: plot, building: building, pavilion: pavilion)
        for mount in layout.mounts where mount.kind == .cooler {
            let cooler = mount.point
            let lens = IsoProjection.project(origin.x + CGFloat(cooler.x + 7) / texels,
                                             origin.y + CGFloat(cooler.y + 10) / texels,
                                             CGFloat(cooler.z + 5) / texels)
            context.fill(Path(CGRect(x: lens.x - 2 * pixel, y: lens.y - pixel, width: 4 * pixel, height: 2 * pixel)),
                         with: .color(Color(red: 0.54, green: 1, blue: 0.78).opacity(lit)))
        }
    }

    /// Courtyard fountain centre in civic-plot local coordinates.
    static let civicFountainCenter = CGPoint(x: 11, y: 10.6)

    private static let kiln = DistrictStyle.style(for: .civic).accent

}

// MARK: - Damaged plots and repair crews

extension CityRenderer {
    func ruinTier(for plot: CityPlot) -> RuinTier? {
        if let ruinTiers { return ruinTiers[plot.id] }
        return RuinTier.tier(for: plot)
    }

    func ruinClearsLeisure(at point: CGPoint) -> Bool {
        if ruinTiers != nil { return ruinAprons.contains { $0.contains(point) } }
        return scape.plots.contains { CityVoxelRuins.apron(of: $0).contains(point) && ruinTier(for: $0)?.dark == true }
    }

    /// Two dim levels and a brief blackout; the same step controls baked glass
    /// and emitted point lights. Reduced motion holds the middle warning level.
    func ruinWarning(for plot: CityPlot) -> Int {
        guard !reduceMotion else { return 2 }
        let phase = (Int(ruinTime * 5) &+ Int(CityRandom.stringHash(plot.id))) & 15
        switch phase {
        case 2, 9: return 0
        case 1, 3, 8, 10: return 1
        default: return 2
        }
    }

    func drawRuinRibbon(context: inout GraphicsContext, x: CGFloat, y: CGFloat, z: CGFloat,
                        sample: CityPalette.Sample, wind: Double) {
        let tick = reduceMotion ? 0 : Int(ruinTime * (3 + 4 * wind))
        let phase = (tick &+ Int(x + y)) & 3
        let at = IsoProjection.project(x, y, z)
        let key = "ruin.ribbon.\(phase)"
        drawVoxel(context: &context, key: key, at: at, surfaceZ: z, nearbyLights: false) {
            CityVoxelRuins.ribbon(phase: phase)
        }
    }

    /// Ruin stamps used by the deterministic overlay and its standalone previews.
    func drawRuinStamp(context: inout GraphicsContext, key: String, at point: CGPoint,
                       sample: CityPalette.Sample, build: () -> CityVoxelStack) {
        let stride = 2
        let stamp = CityVoxelCache.shared.sprite(key: key, angle: 0, sample: sample, lights: [],
                                                storm: storm, flash: false, stride: stride) {
            build().rasterize(stride: stride)
        }
        stamp.draw(in: context, at: point, scale: 1, frame: nil)
    }

    private final class FractureInk {
        let fissures: Path
        let rock: Path
        let voids: Path

        init(fissures: Path, rock: Path, voids: Path = Path()) {
            self.fissures = fissures
            self.rock = rock
            self.voids = voids
        }
    }

    private static let fractureCache: NSCache<NSString, FractureInk> = {
        let cache = NSCache<NSString, FractureInk>()
        cache.countLimit = 128
        return cache
    }()

    private func fractureInk(for plot: CityPlot, z: CGFloat, collapsed: Bool, build: () -> FractureInk) -> FractureInk {
        let key = "\(plot.id):\(plot.x):\(plot.y):\(plot.w):\(plot.d):\(z):\(collapsed)" as NSString
        if let ink = Self.fractureCache.object(forKey: key) { return ink }
        let ink = build()
        Self.fractureCache.setObject(ink, forKey: key)
        return ink
    }

    private func addFractureLine(_ path: inout Path, _ points: [CGPoint]) {
        CityPixelGrid.detail.addPolyline(&path, points)
    }

    private func addFractureFace(_ path: inout Path, _ points: [CGPoint]) {
        CityPixelGrid.detail.addPolygon(&path, points)
    }

    private func paintFractureLines(_ context: inout GraphicsContext, _ path: Path, _ tint: Color, width: CGFloat) {
        context.fill(path, with: .color(tint))
    }

    /// Fractured flags and broken rim faces are continuous with one another.
    /// They paint before the podium's receiver shadows, not over the buildings.
    func drawRuinPodium(context: inout GraphicsContext, plot: CityPlot, z: CGFloat, tier: RuinTier,
                        sample: CityPalette.Sample) {
        let seed = CityRandom.stringHash(plot.id)
        if tier == .collapsed {
            drawCollapseGround(context: &context, plot: plot, z: z, seed: seed, sample: sample)
            return
        }
        let ink = fractureInk(for: plot, z: z, collapsed: false) { abandonedGroundInk(plot: plot, z: z, seed: seed) }
        let fracture = nightified(RGB(r: 71, g: 66, b: 69), sample: sample, attenuation: 0.72)
        paintFractureLines(&context, ink.fissures, fracture.opacity(0.84), width: 0.65)
        context.fill(ink.rock, with: .color(nightified(RGB(r: 114, g: 107, b: 95), sample: sample)))
    }

    private func abandonedGroundInk(plot: CityPlot, z: CGFloat, seed: UInt32) -> FractureInk {
        var seams = Path(), gravel = Path()
        for side in [false, true] {
            let length = side ? plot.d : plot.w
            let depth = side ? plot.w : plot.d
            let fraction = CGFloat(side ? (seed >> 7) % 15 : seed % 17) / 100
            let start = length * ((side ? 0.28 : 0.54) + fraction)
            let scale = min(1.0, length * 0.14, depth * 0.18)
            func point(_ u: CGFloat, _ v: CGFloat, _ h: CGFloat = 0) -> CGPoint {
                side ? IsoProjection.project(plot.x + plot.w - v * scale, plot.y + start + u * scale, z + h)
                     : IsoProjection.project(plot.x + start + u * scale, plot.y + plot.d - v * scale, z + h)
            }
            let gap = point(0.32, 0.26)
            addFractureLine(&seams, [gap, point(0.06, 0.75), point(0.33, 1.10), point(-0.14, 1.55), point(-0.02, 1.96)])
            addFractureLine(&seams, [point(0.33, 1.10), point(0.72, 1.28), point(0.85, 1.61)])
            for chip in 0..<3 {
                let u = -0.42 + CGFloat(chip) * 0.37
                let v = 0.23 + CGFloat(chip % 2) * 0.42
                CityPixelGrid.detail.addCell(&gravel, at: point(u + 0.05, v + 0.10), cells: chip == 1 ? 2 : 1)
            }
        }
        return FractureInk(fissures: seams, rock: gravel)
    }

    private func collapseGroundInk(plot: CityPlot, z: CGFloat, seed: UInt32) -> FractureInk {
        let floating = plot.isCivic
        var voids = Path(), rock = Path(), branches = Path()
        for side in [false, true] {
            let length = side ? plot.d : plot.w
            let depth = side ? plot.w : plot.d
            let offset = CGFloat((side ? seed >> 7 : seed) % 19) / 100
            let along = length * ((side ? 0.29 : 0.55) + offset)
            let breadth = min(1.6, length * 0.14, depth * 0.18)
            let run = min(5.2, depth * 0.40)
            func world(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
                side ? CGPoint(x: plot.x + plot.w - v, y: plot.y + along + u)
                     : CGPoint(x: plot.x + along + u, y: plot.y + plot.d - v)
            }
            func point(_ u: CGFloat, _ v: CGFloat, _ height: CGFloat? = nil) -> CGPoint {
                let p = world(u * breadth, v * run)
                return IsoProjection.project(p.x, p.y, height ?? z)
            }

            let lip = point(0, 0)
            let fork = point(0.16, 0.40)
            let tip = point(-0.64, 0.98)
            addFractureFace(&voids, [point(-0.38, 0), point(-0.30, 0.20), point(-0.03, 0.31), point(-0.25, 0.52),
                                     point(-0.18, 0.66), tip, point(-0.01, 0.63), point(-0.04, 0.51), fork,
                                     point(0.19, 0.27), point(0.05, 0.15), point(0.22, 0)])
            let footZ = z * 0.08
            addFractureFace(&voids, [point(-0.38, 0), point(0.22, 0), point(0.10, 0, footZ), point(-0.18, 0, footZ)])
            addFractureFace(&rock, [point(-0.38, 0), point(-0.30, 0.20), point(-0.03, 0.31), point(-0.25, 0.52),
                                    point(-0.18, 0.66), tip, point(-0.28, 0.67), point(-0.43, 0.53),
                                    point(-0.19, 0.31), point(-0.43, 0.21), point(-0.48, 0)])
            addFractureLine(&branches, [fork, point(0.65, 0.43), point(0.89, 0.69), point(1.51, 0.76)])
            addFractureLine(&branches, [point(-0.25, 0.52), point(-0.83, 0.50), point(-1.05, 0.65), point(-1.54, 0.65)])
            if !floating {
                let breakGround = point(0.04, -0.09, 0)
                addFractureFace(&voids, [point(-0.17, 0, footZ), lip, point(0.10, 0, footZ),
                                         point(0.19, -0.07, 0), point(0.51, -0.23, 0), breakGround])
                addFractureLine(&branches, [breakGround, point(-0.33, -0.15, 0), point(-0.54, -0.25, 0)])
            }
        }
        return FractureInk(fissures: branches, rock: rock, voids: voids)
    }

    private func drawCollapseGround(context: inout GraphicsContext, plot: CityPlot, z: CGFloat, seed: UInt32,
                                    sample: CityPalette.Sample) {
        let ink = fractureInk(for: plot, z: z, collapsed: true) { collapseGroundInk(plot: plot, z: z, seed: seed) }
        let floating = plot.isCivic
        let fracture = nightified(RGB(r: 53, g: 41, b: 41), sample: sample, attenuation: 0.65)
        context.fill(ink.rock, with: .color(nightified(RGB(r: 137, g: 105, b: 84), sample: sample)))
        context.fill(ink.voids, with: .color(fracture))
        paintFractureLines(&context, ink.fissures, fracture.opacity(0.88), width: 0.72)

        for side in [false, true] {
            let length = side ? plot.d : plot.w
            let offset = CGFloat((side ? seed >> 7 : seed) % 19) / 100
            let along = length * ((side ? 0.29 : 0.55) + offset)
            let spill = side ? CGPoint(x: plot.x + plot.w, y: plot.y + along)
                             : CGPoint(x: plot.x + along, y: plot.y + plot.d)
            let scale = CityScale.texels(min(1.32, length * 0.15))
            let drop = floating ? 0 : CityScale.texels(z)
            let origin = floating
                ? CGPoint(x: spill.x - (side ? 0.45 : 0), y: spill.y - (side ? 0 : 0.45))
                : spill
            let at = IsoProjection.project(origin.x, origin.y, z)
            let hash = (seed &+ (side ? 819 : 0)) & 31
            let key = "ruin.fallout.\(hash).\(side).\(drop).\(scale)"
            let build = { CityVoxelRuins.fallout(seed: hash, side: side, drop: drop, scale: scale) }
            drawVoxel(context: &context, key: key, at: at, surfaceZ: z, nearbyLights: false, build: build)
        }
    }

    func drawRuinAsh(context: inout GraphicsContext, at mouth: CGPoint, seed: UInt32,
                     sample: CityPalette.Sample, time: TimeInterval, wind: Double, tier: RuinTier) {
        guard tier != .abandoned else { return }
        if tier == .collapsed {
            drawCollapseAsh(context: &context, at: mouth, seed: seed, sample: sample, time: time, wind: wind)
            return
        }
        let ash = nightified(RGB(r: 195, g: 169, b: 132), sample: sample, attenuation: 0.18)
        let period = 5.6
        let clock = reduceMotion ? 0 : time.truncatingRemainder(dividingBy: period) / period
        let offset = Double(seed % 89) / 89
        let count = 5
        for wisp in 0..<count {
            let raw = clock + offset + Double(wisp) / Double(count)
            let phase = raw - floor(raw)
            let opacity = sin(phase * .pi) * (0.53 - phase * 0.29)
            let sweep = 0.65 * (sin(phase * 6 + Double(wisp)) - sin(Double(wisp)))
            let x = mouth.x + CGFloat(sweep + (2 + wind * 4) * phase * phase)
            let y = mouth.y - CGFloat(phase) * 13
            var cluster = Path()
            CityFantasyFX.addBillow(&cluster, CGPoint(x: x, y: y), 7 + 8 * phase)
            context.fill(cluster, with: .color(ash.opacity(opacity)))
        }
    }

    private func drawCollapseAsh(context: inout GraphicsContext, at mouth: CGPoint, seed: UInt32,
                                 sample: CityPalette.Sample, time: TimeInterval, wind: Double) {
        let soot = nightified(RGB(r: 62, g: 53, b: 58), sample: sample, attenuation: 0.38)
        let ash = nightified(RGB(r: 145, g: 118, b: 101), sample: sample, attenuation: 0.50)
        let high = nightified(RGB(r: 196, g: 169, b: 147), sample: sample, attenuation: 0.42)
        let clock = reduceMotion ? 0 : time.truncatingRemainder(dividingBy: 6.8) / 6.8
        let offset = Double(seed % 89) / 89
        // Old billows go behind the darker fresh core. Start with a sorted
        // phase so a puff wrapping to the base never jumps the draw order.
        let count = 9
        let cycle = (clock + offset) * Double(count)
        let first = (cycle - floor(cycle)) / Double(count)
        for puff in (0..<count).reversed() {
            let phase = first + Double(puff) / Double(count)
            let lift = phase * (18 + phase * 7)
            let bend = phase * phase * (3 + wind * 6)
            let churn = sin(phase * 13 + Double(seed % 7)) * 2 * phase
            let x = mouth.x + CGFloat(bend + churn)
            let y = mouth.y - CGFloat(lift)
            let size = CGFloat(18 + phase * 22)
            let fade = sin(phase * .pi) * (0.91 - phase * 0.50)
            var shadow = Path()
            CityFantasyFX.addBillow(&shadow, CGPoint(x: x, y: y), size)
            context.fill(shadow, with: .color(soot.opacity(fade)))
            var crown = Path()
            let offset = size * CityFantasyFX.texel * 0.18
            CityFantasyFX.addBillow(&crown, CGPoint(x: x + offset, y: y - offset), size * 0.55)
            context.fill(crown, with: .color((puff.isMultiple(of: 3) ? high : ash).opacity(fade * 0.55)))
        }
    }
}

extension CityRenderer {
    /// Sidewalk and podium furniture resolved by `CityPlacementResolver`:
    /// benches and planters along the streets, corner planters on each GPU
    /// podium, hydrants at intersection corners, mailboxes at plot corners.
    /// Draws at the prop's own surface height and stamp angle, exactly the
    /// oriented footprint occupancy and the depth scene hold, from the
    /// depth-sorted pass so props in front of a podium paint over it.
    func drawStreetProp(
        context: inout GraphicsContext,
        prop: CityPlacementPlan.Prop,
        sample: CityPalette.Sample
    ) {
        let anchor = IsoProjection.project(prop.x, prop.y, prop.z)
        switch prop.kind {
        case .bench:
            drawVoxel(context: &context, key: "prop.bench", at: anchor, angle: prop.angleStep, surfaceZ: prop.z) { CityVoxelProps.bench() }
        case let .planter(seed):
            let variant = Self.planterVariant(seed: seed)
            let wilted = ruinClearsLeisure(at: CGPoint(x: prop.x, y: prop.y))
            drawVoxel(context: &context, key: "prop.planter.\(variant).\(wilted)", at: anchor,
                      angle: prop.angleStep, surfaceZ: prop.z) {
                CityVoxelProps.planter(variant: variant, wilted: wilted)
            }
        case .hydrant:
            drawVoxel(context: &context, key: "prop.hydrant", at: anchor, angle: prop.angleStep, surfaceZ: prop.z) { CityVoxelProps.hydrant() }
        case .mailbox:
            drawVoxel(context: &context, key: "prop.mailbox", at: anchor, angle: prop.angleStep, surfaceZ: prop.z) { CityVoxelProps.mailbox() }
        }
        return
    }

    nonisolated static func planterVariant(seed: Int) -> Int { (seed >> 8) & 3 }

    enum TrafficSignalPart {
        /// Mast, arm and head in one: the ground shadow pass.
        case whole
        case mast
        case arm(CityTrafficControl.Aspect)
    }

    /// Signal mast on its sidewalk corner, the arm reaching over the lane
    /// and the head lit in the approach's current aspect. Stamps are cached
    /// by arm length and aspect; the stamp angle orients the arm.
    func drawTrafficSignal(
        context: inout GraphicsContext,
        post: CityPlacementPlan.TrafficSignalPost,
        part: TrafficSignalPart,
        sample: CityPalette.Sample
    ) {
        let ground = IsoProjection.project(post.position.x, post.position.y, 0)
        let arm = post.armTexels
        switch part {
        case .whole:
            drawVoxel(context: &context, key: "prop.signal.\(arm).\(post.leftMounted)", at: ground, angle: post.angleStep) {
                CityVoxelProps.signalSilhouette(armTexels: arm).reflectingY(post.leftMounted)
            }
        case .mast:
            drawVoxel(context: &context, key: "prop.signal.mast", at: ground, angle: post.angleStep) {
                CityVoxelProps.signalMast()
            }
        case let .arm(aspect):
            let middle = post.world(CGFloat(arm) / 2, 0)
            drawVoxel(context: &context, key: "prop.signal.arm.\(arm).\(aspect).\(post.leftMounted)", at: ground, angle: post.angleStep,
                      lightCenter: IsoProjection.project(middle.x, middle.y, 0)) {
                CityVoxelProps.signalArm(armTexels: arm, aspect: aspect).reflectingY(post.leftMounted)
            }
        }
        return
    }

    /// STOP post on the curb beside the bar, face toward the oncoming driver.
    func drawStopSign(
        context: inout GraphicsContext,
        post: CityPlacementPlan.StopSignPost,
        sample: CityPalette.Sample
    ) {
        let ground = IsoProjection.project(post.position.x, post.position.y, 0)
        drawVoxel(context: &context, key: "prop.stop", at: ground, angle: post.angleStep) { CityVoxelProps.stopSign() }
        return
    }

    private static let campTentVoxelKeys = (0..<3).map { "camp-tent-\($0)" }
    private static let occupiedCampTentVoxelKeys = (0..<3).map { "camp-tent-\($0).occupied" }
    private static let campBenchVoxelKeys = (0..<2).map { "camp-bench-\($0)" }

    func drawCampgroundClearings(context: inout GraphicsContext, plan: CityRenderPlan,
                                 chasm: CGRect?, sample: CityPalette.Sample, tentCount: Int) {
        let cull = plan.visibleRect.insetBy(dx: -44, dy: -24)
        let sunnyGrass = Self.mixed(CalmCityStyle.ground, CalmCityStyle.paper, 0.14)
        var grass = CityPalette.nightify(sunnyGrass, night: sample.night)
        if storm {
            // Pre-washed: the plate under the clearing already carries the storm wash.
            grass = Self.mixed(grass, Self.stormWashInk, Self.stormWashOpacity(night: sample.night))
        }
        let color = grass.color.opacity(0.74)
        for camp in staticPaths.campgrounds {
            if chasm?.insetBy(dx: -6, dy: -6).contains(camp.center) == true { continue }
            let point = IsoProjection.project(camp.center.x, camp.center.y)
            guard cull.contains(point) else { continue }
            CityPixelGrid.wash(&context, at: point, rx: 40, ry: 20, color: color)
        }
    }

    /// One clearing paints as separately depth-sorted parts (hearth, each
    /// tent, each log), each with a tight world box, so a camper seated
    /// behind a tent sorts behind that tent rather than behind the camp.
    func enqueueCampgrounds(queue: inout CityLiveQueue, plan: CityRenderPlan, chasm: CGRect?, frame: CityFrameState,
                            sample: CityPalette.Sample, band: ZoomBand, date: Date) {
        let tentCount = frame.campground.tentCount
        let campersSheltering = !frame.policy.campersOutside
        let lighting = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm)
        let caster = shadowPainter(lighting)
        for (index, camp) in staticPaths.campgrounds.enumerated() {
            if chasm?.insetBy(dx: -6, dy: -6).contains(camp.center) == true { continue }
            let center = camp.center
            let extent = CityWorldBox.around(x: center.x, y: center.y, radius: tentCount == 0 ? 1.8 : 3.4,
                                             z0: 0, z1: tentCount == 0 ? 0.8 : 1.4)
            guard plan.visibleRect.intersects(extent.projectedBounds.insetBy(dx: -10, dy: -10)) else { continue }
            let state = frame.campgroundState(index: index, center: center, seed: camp.seed,
                                              date: date, reduceMotion: reduceMotion)
            let angle = camp.headingStep

            func part(_ id: String, _ rect: CGRect, height: CGFloat,
                      draw: @escaping @MainActor (CityRenderer, inout GraphicsContext) -> Void) {
                // Cast the rotated ridge and ropes, not the hit rectangle.
                queue.shadows.add { ctx in draw(caster, &ctx) }
                let box = CityWorldBox(minX: rect.minX, maxX: rect.maxX, minY: rect.minY, maxY: rect.maxY,
                                       minZ: 0, maxZ: height)
                let bounds = box.projectedBounds
                queue.enqueue(CitySceneEntity(
                    id: id, layer: .world, anchor: CityWorldAnchor(x: rect.midX, y: rect.midY, z: 0),
                    sortKey: box.centroidKey, box: box, screenBounds: bounds,
                    projectedVisualBounds: bounds.insetBy(dx: -2, dy: -2), hitTarget: .campground(index)
                )) { ctx in draw(self, &ctx) }
            }
            func pivot(_ texel: (Int, Int)) -> CGPoint {
                let p = camp.world(CGPoint(x: CGFloat(texel.0) / CityCampgroundLayout.texelsPerUnit,
                                           y: CGFloat(texel.1) / CityCampgroundLayout.texelsPerUnit))
                return IsoProjection.project(p.x, p.y)
            }

            let hearth = CityCampgroundLayout.hearth
            let hearthRect = camp.worldRect(hearth)
            part("campground-\(index)-fire", hearthRect, height: hearth.height) { painter, context in
                if painter.shadowLighting == nil && state.fireIntensity > 0 {
                    drawCampgroundFlame(context: &context, center: center, angle: angle, state: state,
                                        sample: sample, date: date, seed: camp.seed, wind: frame.mood.wind)
                } else {
                    painter.drawVoxel(context: &context, key: "camp-hearth", at: IsoProjection.project(center.x, center.y),
                                      angle: angle, scale: CityScale.campgroundScale) {
                        CityVoxelProps.campHearth()
                    }
                }
            }

            guard state.tentCount > 0 else {
                let bedroll = CityCampgroundLayout.bedroll
                part("campground-\(index)-bedroll", camp.worldRect(bedroll), height: bedroll.height) { painter, context in
                    painter.drawVoxel(context: &context, key: "camp-bedroll", at: pivot(CityVoxelProps.campBedrollPivot),
                                      angle: angle, scale: CityScale.campgroundScale) {
                        CityVoxelProps.campBedroll()
                    }
                }
                continue
            }
            for tentIndex in 0..<min(state.tentCount, CityCampgroundLayout.tents.count) {
                let tent = CityCampgroundLayout.tents[tentIndex]
                let rect = camp.worldRect(tent).union(camp.worldRect(tent.backpack))
                let site = camp.world(tent.center)
                part("campground-\(index)-tent-\(tentIndex)", rect, height: tent.height) { painter, context in
                    let occupied = campersSheltering && painter.shadowLighting == nil
                    let keys = occupied ? Self.occupiedCampTentVoxelKeys : Self.campTentVoxelKeys
                    painter.drawVoxel(context: &context, key: keys[tentIndex],
                                      at: IsoProjection.project(site.x, site.y), angle: angle, scale: CityScale.campgroundScale) {
                        CityVoxelProps.campTent(index: tentIndex, occupied: occupied)
                    }
                }
            }
            for (benchIndex, bench) in CityCampgroundLayout.benches.enumerated() {
                part("campground-\(index)-bench-\(benchIndex)", camp.worldRect(bench),
                     height: bench.height) { painter, context in
                    painter.drawVoxel(context: &context, key: Self.campBenchVoxelKeys[benchIndex],
                                      at: pivot(CityVoxelProps.campBenchPivots[benchIndex]), angle: angle,
                                      scale: CityScale.campgroundScale) {
                        CityVoxelProps.campBench(index: benchIndex)
                    }
                }
            }
            let thermos = CityCampgroundLayout.thermos
            part("campground-\(index)-thermos", camp.worldRect(thermos), height: thermos.height) { painter, context in
                painter.drawVoxel(context: &context, key: "camp-thermos", at: pivot(CityVoxelProps.campThermosPivot),
                                  angle: angle, scale: CityScale.campgroundScale) {
                    CityVoxelProps.campThermos()
                }
            }
        }
    }

    private func drawCampgroundFlame(context: inout GraphicsContext, center: CGPoint, angle: Int,
                                    state: CityCampgroundState, sample: CityPalette.Sample,
                                    date: Date, seed: Int, wind: Double) {
        let origin = IsoProjection.project(center.x, center.y)
        let scale = CityScale.campgroundScale
        let seconds = date.timeIntervalSinceReferenceDate + Double(seed % 251) / 29
        let frames = Double(CityVoxelProps.campfireFlameFrameCount)
        let frame = reduceMotion ? 0 : Int(CityWorldDirector.positiveRemainder(seconds * 9, frames))
        let coals = state.fireIntensity < CityVoxelProps.campfireCoalsThreshold
        let key = coals ? "campfire-coals" : "campfire-\(frame)"
        let build = { coals ? CityVoxelProps.campfireCoals() : CityVoxelProps.campfire(frame: frame) }
        drawVoxel(context: &context, key: key, at: origin, angle: angle, scale: scale, build: build)
        guard !coals else { return }
        CityWeatherFX.drawCampfireSparks(context: &context, at: IsoProjection.project(center.x, center.y, CityScale.Prop.campfire.height),
                                        time: seconds, intensity: state.fireIntensity, wind: wind,
                                        stoke: state.stokeProgress, reduceMotion: reduceMotion)
    }

    func streetLampLevel(at point: CGPoint) -> Double {
        let stage = roadCondition?.lampStage(at: point) ?? .maintained
        guard stage < .overgrown, !power.lampOut(point) else { return 0 }
        return stage == .weathered ? 0.55 : 1
    }

    func drawStreetLampFixture(
        context: inout GraphicsContext,
        point: CGPoint,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        multiplier: Double
    ) {
        let ground = IsoProjection.project(point.x, point.y, 0)
        let stage = roadCondition?.lampStage(at: point)
        guard stage != .reclaimed else { return }
        let level = streetLampLevel(at: point)
        let off = level == 0
        if stage == .derelict {
            drawVoxel(context: &context, key: "prop.lantern.derelict", at: ground) { CityVoxelProps.derelictLantern() }
            return
        }
        if stage == nil && off && power.lampFallen(point) {
            drawVoxel(context: &context, key: "prop.lantern.broken", at: ground) { CityVoxelProps.brokenLantern() }
            if shadowLighting == nil && !reduceMotion && voxelFrame?.policy.wet != true {
                let tick = Int(ruinTime * 12) &+ Int(point.x * 13 + point.y * 7)
                if tick & 15 < 5 {
                    var sparks = Path()
                    for i in 0..<6 {
                        let t = CGFloat((tick + i * 3) & 7) / 8
                        let x = point.x + 0.88 + t * CGFloat(i - 3) * 0.13
                        let z = 0.15 + t * (1 - t) * CGFloat(i + 2) * 0.39
                        CityFantasyFX.addTexel(&sparks, IsoProjection.project(x, point.y + t * 0.15, z), 2)
                    }
                    CityFantasyFX.fill(&context, sparks, 0xFFE889, 0.98)
                }
            }
            return
        }
        let intensity = level * (voxelFrame?.localIntensity ?? lighting.localLightIntensity)
        let emissionStep = min(8, Int((intensity * 8).rounded()))
        drawVoxel(context: &context, key: off ? "prop.lantern.off" : "prop.lantern.\(emissionStep)", at: ground) {
            CityVoxelProps.lantern(emission: UInt8(emissionStep * 30), blackedOut: off)
        }
        return
    }

    // MARK: - Trees

    static func treeSpecies(for tree: Tree, lollipop: Bool = false) -> (speciesKey: Int, blooming: Bool) {
        let species = tree.speciesKey(lollipop: lollipop)
        return (species, tree.isBlooming(speciesKey: species))
    }

    /// Wind clock for animated tree sheets; nil renders the settled frame.
    struct TreeWind {
        let date: Date
        let speed: Double
        var gust: Double = 0
    }

    /// Every species draws at every band. At city and street zoom, pine and
    /// blossom trees play their wind-sway sheet (driven by `wind`, scaled
    /// by cluster load); everywhere else they use the static sprite or the
    /// procedural voxel tree, so no zoom level can drop a tree.
    func drawTree(
        context: inout GraphicsContext,
        tree: Tree,
        sample: CityPalette.Sample,
        nightAttenuation: Double = 0.6,
        lollipop: Bool = false,
        band: ZoomBand = .province,
        wind: TreeWind? = nil,
        surfaceZ: CGFloat = 0
    ) {
        drawVoxelTree(context: &context, tree: tree, lollipop: lollipop, surfaceZ: surfaceZ, wind: wind)
        return
    }

    // MARK: - Traffic

    static func drawsFarTraffic(in _: ZoomBand) -> Bool { true }

    func vehicleDepthBox(_ car: CityVehicle) -> CityWorldBox {
        return CityVoxelVehicles.depthBox(for: car)
    }

    func vehicleVisualBounds(_ car: CityVehicle) -> CGRect {
        return CityVoxelVehicles.projectedBounds(for: car)
    }

    func drawVehicle(
        context: inout GraphicsContext, car: CityVehicle, sample: CityPalette.Sample,
        headlightsOn: Bool = false, hazardOn: Bool = false,
        hitSink: CitySceneHitSink? = nil, hit: CitySceneEntity? = nil, locator: CityTelemetryLocator? = nil
    ) {
        let center = car.voxelCenter
        let appearance = CityVoxelVehicles.appearance(for: car, headlightsOn: headlightsOn && shadowLighting == nil,
                                                      hazardOn: hazardOn && shadowLighting == nil,
                                                      braking: car.braking && shadowLighting == nil)
        drawVoxel(context: &context, key: appearance.cacheKey, at: IsoProjection.project(center.x, center.y, car.surfaceZ),
                  angle: car.voxelHeading.angle, surfaceZ: car.surfaceZ, hitSink: hitSink, hit: hit, locator: locator) {
            appearance.build()
        }
        return
    }
}

extension CityRenderer {
    // MARK: - Backdrop

    private static let starPositions: [(x: CGFloat, y: CGFloat, radius: CGFloat)] = (0..<46).map { index in
        let hash = UInt(bitPattern: Self.byteHash("atlas-star-\(index)"))
        return (CGFloat(hash % 997) / 997, CGFloat((hash >> 10) % 991) / 991,
                0.0011 + CGFloat((hash >> 20) % 3) * 0.0005)
    }

    private static var cachedStarTwinkles = (step: Int.min, values: [Double](repeating: 0, count: starPositions.count))

    private static let backdropCloudRows: [(seed: Double, y: CGFloat, pace: Double, scale: CGFloat, opacity: Double)] = [
        (0.14, 0.10, 0.85, 0.85, 0.80),
        (0.78, 0.14, 1.05, 0.95, 0.85),
        (0.34, 0.22, 0.95, 0.75, 0.72),
    ]

    /// The sheet behind the plate. A bokashi wash runs from the hour's
    /// zenith pigment to bare paper by mid-frame, so the land sits on paper
    /// like a printed map rather than hovering in a gradient.
    func drawBackdrop(
        context: inout GraphicsContext,
        size: CGSize,
        sample: CityPalette.Sample,
        date: Date = Date(timeIntervalSinceReferenceDate: 0),
        tier: WeatherTier = .calm,
        wind: Double = ClusterMood.calm.wind,
        cloudTravel: Double? = nil,
        shootingStars: [CityFantasyFrame.ShootingStar] = [],
        omens: CitySkyOmens = CitySkyOmens(frame: .empty)
    ) {
        Self.drawBackdropPaper(context: &context, size: size, sample: sample, doomsday: omens.doomsday)
        drawBackdropSky(context: &context, size: size, sample: sample, date: date, tier: tier,
                        wind: wind, cloudTravel: cloudTravel, shootingStars: shootingStars, omens: omens)
    }

    static func drawBackdropPaper(context: inout GraphicsContext, size: CGSize, sample: CityPalette.Sample, doomsday: Bool) {
        // The lower sheet stays close to bare paper at every daylight hour;
        // only the band behind the far rim takes the hour's pigment.
        let sheet = Self.mixed(sample.skyHorizon, CalmCityStyle.paper, 0.78 * (1 - sample.night))
        let stops: [(Double, RGB)] = doomsday ? [
            (0, RGB(r: 38, g: 24, b: 45)), (0.15, RGB(r: 131, g: 55, b: 67)),
            (0.31, RGB(r: 190, g: 112, b: 61)), (0.56, RGB(r: 74, g: 41, b: 61)),
            (1, RGB(r: 33, g: 26, b: 44))
        ] : [
            (0, sample.skyTop), (0.22, Self.mixed(sample.skyTop, sample.skyHorizon, 0.58)),
            (0.44, sample.skyHorizon), (0.7, sheet), (1, sheet)
        ]
        // Butt adjacent ink bands on whole rows, including at fractional sizes.
        var upper = 1
        for row in 0..<40 {
            let f = (Double(row) + 0.5) / 40
            while f > stops[upper].0 { upper += 1 }
            let (a, from) = stops[upper - 1], (b, to) = stops[upper]
            let ink = Self.mixed(from, to, (f - a) / (b - a))
            let y = (size.height * CGFloat(row) / 40).rounded(.up)
            let end = (size.height * CGFloat(row + 1) / 40).rounded(.up)
            context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: end - y)), with: .color(ink.color))
        }
    }

    func drawBackdropSky(
        context: inout GraphicsContext, size: CGSize, sample: CityPalette.Sample, date: Date,
        tier: WeatherTier, wind: Double, cloudTravel: Double?,
        shootingStars: [CityFantasyFrame.ShootingStar], omens: CitySkyOmens
    ) {
        let unit = min(size.width, size.height)
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let celestialVisibility = CityWeatherFX.celestialVisibility(tier: tier)
        let travel = reduceMotion ? 0 : cloudTravel ?? time * CityWeatherFX.cloudDriftSpeed(wind: wind)
        if sample.night > 0.3 {
            let step = Int(floor(time * 8))
            if Self.cachedStarTwinkles.step != step {
                Self.cachedStarTwinkles.step = step
                for index in Self.starPositions.indices {
                    Self.cachedStarTwinkles.values[index] = CityWeatherFX.starTwinkle(index: index, time: Double(step) / 8)
                }
            }
            let strength = 0.62 * min(1, (sample.night - 0.3) / 0.5) * celestialVisibility
            let pigment = CalmCityStyle.moon.color
            for (index, star) in Self.starPositions.enumerated() {
                let x = star.x * size.width, y = star.y * size.height * 0.46
                let r = unit * star.radius
                let fade = 1 - Double(star.y) * 0.6
                let starRect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                context.fill(
                    Path(starRect),
                    with: .color(pigment.opacity(strength * fade * Self.cachedStarTwinkles.values[index]))
                )
            }
            let pixel = max(1, (unit / 320).rounded())
            for star in shootingStars {
                CityFantasyFX.drawShootingStar(context: &context, star: star, size: size, pixel: pixel,
                                               alpha: min(1, strength * 1.6))
            }
        }
        if omens.abyss != nil, tier == .storm, !reduceMotion {
            let pulse = CitySkyOmens.lightning(time)
            if pulse > 0 {
                let step = (size.height / 40).rounded(.up)
                for row in 0..<13 {
                    let strip = CGRect(x: 0, y: CGFloat(row) * step, width: size.width, height: step)
                    CityFantasyFX.fill(&context, Path(strip), 0x97FFDA, (0.26 - 0.02 * Double(row)) * pulse)
                }
            }
        }
        drawPixelBackdropClouds(context: &context, size: size, sample: sample, travel: travel, tier: tier)
        drawSheetKey(context: &context, size: size, sample: sample)
        if !omens.doomsday && sample.sunOpacity > 0 {
            var sun = context
            sun.opacity *= sample.sunOpacity * celestialVisibility
            drawPixelSun(context: &sun, size: size, sample: sample)
        }
        if omens.carcosa {
            let presence = omens.blackStarVisibility(night: sample.night)
            guard presence > 0 else { return }
            for (index, moon) in CitySkyOmens.moons.enumerated() {
                let center = CGPoint(x: size.width * moon.x, y: size.height * moon.y)
                drawPixelMoon(context: &context, center: center, diameter: unit * (index == 0 ? 0.072 : 0.044),
                              presence: presence * 0.82, waxing: index == 0)
            }
            var corona = Path(), cores = Path()
            for (index, star) in CitySkyOmens.blackStars.enumerated() {
                let p = max(1, (unit * (index % 3 == 0 ? 0.0022 : 0.0015)).rounded())
                let x = (star.x * size.width / p).rounded() * p
                let y = (star.y * size.height / p).rounded() * p
                for row in -3...3 {
                    let w = CGFloat([2, 1, 0, 0][abs(row)])
                    let strip = CGRect(x: x - w * p, y: y + CGFloat(row) * p, width: p * (2 * w + 1), height: p)
                    corona.addRect(strip.insetBy(dx: -p * 0.6, dy: -p * 0.6))
                    cores.addRect(strip)
                }
            }
            CityFantasyFX.fill(&context, corona, 0xF4D895, presence * 0.68)
            CityFantasyFX.fill(&context, cores, 0x100F20, presence)
            return
        }
        let presence = sample.moonOpacity * celestialVisibility
        if presence > 0 {
            let diameter = unit * 0.11
            let position = CityLighting.celestialPosition(palette: sample)
            let anchor = Self.printedCelestialAnchor(arc: position)
            let center = CGPoint(x: size.width * anchor.x, y: size.height * anchor.y)
            drawPixelMoon(context: &context, center: center, diameter: diameter, presence: presence,
                          waxing: CityLighting.waxing(at: date))
        }
    }

    /// Project both bodies onto one continuous shallow arc above the ridge.
    static func printedCelestialAnchor(arc position: CGPoint) -> CGPoint {
        let side = (position.x - 0.48) / 0.30
        return CGPoint(x: 0.5 + 0.37 * tanh(3 * side), y: 0.075 + 0.065 * position.y)
    }

    private func drawPixelBackdropClouds(context: inout GraphicsContext, size: CGSize,
                                         sample: CityPalette.Sample, travel: Double, tier: WeatherTier) {
        let squall = tier >= .surge
        let stamp = Self.chasmMistStamp
        let body = Self.mixed(sample.skyHorizon, squall ? sample.skyTop : CalmCityStyle.paper, squall ? 0.69 : 0.52)
        let base = Self.mixed(body, CalmCityStyle.ink, squall ? 0.37 : 0.17)
        let rim = Self.mixed(body, CalmCityStyle.paper, squall ? 0.12 : 0.36)
        let unit = min(size.width, size.height)
        let scale = max(1, (unit / (squall ? 255 : 390)).rounded())
        for (index, row) in Self.backdropCloudRows.enumerated() {
            let x = CityWeatherFX.wrappedCloudX(seed: row.seed, travel: travel * row.pace, padding: 0.43)
            var cloud = context
            cloud.translateBy(x: (size.width * CGFloat(x)).rounded(), y: (size.height * row.y).rounded())
            cloud.scaleBy(x: index.isMultiple(of: 2) ? scale : -scale, y: scale)
            cloud.opacity *= row.opacity * (squall ? 0.82 : 0.58) * (1 - 0.38 * sample.night)
            cloud.fill(stamp.shadow, with: .color(base.color))
            cloud.fill(stamp.body, with: .color(body.color))
            cloud.fill(stamp.highlight, with: .color(rim.color.opacity(0.64)))
        }
    }

    func islandShadow(for pose: SitePose, receiverZ: CGFloat, lighting: CityLighting.Sample) -> CGRect {
        let r = pose.site.footprint
        let gap = pose.deckZ - receiverZ
        let delta = lighting.displacement(height: gap)
        let center = IsoProjection.project(r.midX + delta.width, r.midY + delta.height, receiverZ)
        let span = (r.width + r.height) * max(0.30, 0.53 - 0.008 * gap)
        let rx = span * IsoProjection.s, ry = span * IsoProjection.fy
        return CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
    }

    /// Project the actual island underside onto the recessed water receiver.
    func drawCanyonReceivers(context: inout GraphicsContext, canyon: CanyonTerrain, plan: CityRenderPlan,
                             lighting: CityLighting.Sample) {
        guard lighting.shadowOpacity > 0, plan.visibleRect.intersects(canyon.paint.waterBounds) else { return }
        var water = context
        water.clip(to: canyon.paint.water)
        water.opacity *= lighting.shadowOpacity
        let caster = shadowPainter(lighting)
        let scale = CityScale.islandScale, z = CanyonTerrain.waterZ
        for plot in plan.lightPlots where plot.isCivic {
            let pose = sitePose(for: plot)
            guard pose.powered, plan.visibleRect.intersects(islandShadow(for: pose, receiverZ: z, lighting: lighting)) else { continue }
            let density = CityVoxelProps.islandTexelsPerUnit
            let width = max(1, Int((plot.w * density).rounded())), depth = max(1, Int((plot.d * density).rounded()))
            let variant = Self.byteHash(plot.id) & 7, era = runtimeEra(for: plot)
            let waterfall = pose.waterfall != nil
            let key = "island.slate.\(width).\(depth).\(variant).\(waterfall).e\(era.rawValue)"
            caster.drawVoxelShadow(context: &water, key: key, at: IsoProjection.project(plot.x + plot.w / 2, plot.y + plot.d / 2, z),
                                   scale: scale, elevation: CityScale.texels((pose.deckZ - z) / scale), layer: .opaqueCast) {
                CityVoxelProps.floatingIsland(width: width, depth: depth, variant: variant, waterfall: waterfall, era: era)
            }
        }
    }

    private static let chasmMistBanks: [(x: Double, y: CGFloat, pace: Double, scale: CGFloat, flip: Bool)] =
        (0..<9).map { index in
            let row = index / 3, column = index % 3
            let hash = UInt(bitPattern: Self.byteHash("chasm-cloud-bank-\(row)-\(column)"))
            return (
                (Double(column) + 0.5 + (Double(hash % 47) / 47 - 0.5) * 0.46) / 3,
                0.22 + 0.62 * (CGFloat(row) + 0.5) / 3,
                0.54 + 0.20 * Double(row), 1.0 + CGFloat((hash >> 12) % 5) * 0.1,
                (hash >> 16) % 2 == 1
            )
        }


    private static let chasmMistStamp: (body: Path, shadow: Path, highlight: Path) = {
        var body = Path(), shadow = Path(), highlight = Path()
        for lobe in 0..<4 {
            let hash = UInt(bitPattern: Self.byteHash("chasm-mist-lobe-\(lobe)"))
            let x = CGFloat(lobe * 20 - 30), y = CGFloat(Int(hash % 5) - 2) * 2
            let rx = CGFloat(17 + (hash >> 6) % 15), ry = CGFloat(6 + (hash >> 12) % 5)
            for dy in stride(from: -ry + 1, to: ry, by: 2) {
                let half = (rx * sqrt(1 - dy * dy / (ry * ry)) / 2).rounded() * 2
                let rect = CGRect(x: x - half, y: y + dy, width: half * 2, height: 2)
                body.addRect(rect)
                if dy > ry * 0.28 { shadow.addRect(rect.offsetBy(dx: 2, dy: 2)) }
                if dy < -ry * 0.42 { highlight.addRect(rect.insetBy(dx: 2, dy: 0)) }
            }
        }
        return (body, shadow, highlight)
    }()

    func drawChasmMist(context: inout GraphicsContext, canyon: CanyonTerrain, visibleRect: CGRect,
                       sample: CityPalette.Sample, travel: Double) {
        let interior = canyon.rim.insetBy(dx: 0.23, dy: 0.23)
        guard !interior.isEmpty else { return }
        let nw = IsoProjection.project(interior.minX, interior.minY)
        let ne = IsoProjection.project(interior.maxX, interior.minY)
        let se = IsoProjection.project(interior.maxX, interior.maxY)
        let sw = IsoProjection.project(interior.minX, interior.maxY)
        let width = ne.x - sw.x, height = se.y - nw.y
        let rect = CGRect(x: sw.x, y: nw.y, width: width, height: height)
        guard rect.intersects(visibleRect) else { return }
        var mist = context
        mist.clip(to: canyon.opening)
        let opacity = 0.17 - 0.08 * sample.night
        let radiusX: CGFloat = 88, radiusY: CGFloat = 22
        let visible = visibleRect.insetBy(dx: -radiusX, dy: -radiusY)
        let padding = Double(radiusX / width)
        let stamp = Self.chasmMistStamp
        let body = nightified(Self.mixed(CalmCityStyle.paper, sample.skyHorizon, 0.45), sample: sample, attenuation: 0.42)
        let shade = nightified(Self.mixed(sample.skyTop, CalmCityStyle.lavender, 0.45), sample: sample, attenuation: 0.48)
        let rim = nightified(Self.mixed(CalmCityStyle.paper, sample.skyHorizon, 0.15), sample: sample, attenuation: 0.36)
        for bank in Self.chasmMistBanks {
            let x = CityWeatherFX.wrappedCloudX(seed: bank.x, travel: travel * bank.pace, padding: padding)
            let point = CGPoint(x: rect.minX + CGFloat(x) * width, y: rect.minY + bank.y * height)
            guard visible.contains(point) else { continue }
            var cloud = mist
            cloud.translateBy(x: point.x, y: point.y)
            cloud.scaleBy(x: bank.flip ? -bank.scale : bank.scale, y: bank.scale)
            cloud.fill(stamp.shadow, with: .color(shade.opacity(opacity * 0.48)))
            cloud.fill(stamp.body, with: .color(body.opacity(opacity * 0.65)))
            cloud.fill(stamp.highlight, with: .color(rim.opacity(opacity * 0.56)))
        }
    }

    func lightningTargets(mood: ClusterMood, plan: CityRenderPlan, camera: CityCamera, size: CGSize,
                          kaiju: CityWorldDirector.KaijuPose, titan: CGRect, time: TimeInterval) -> (CGPoint?, CGPoint?) {
        func visible(_ projected: CGPoint) -> CGPoint? {
            let point = camera.apply(projected)
            return CGRect(origin: .zero, size: size).contains(point) ? point : nil
        }
        var hotRoof: CGPoint?
        var hottest = -Double.infinity
        for plot in plan.visiblePlots {
            guard let node = mood.nodesByPlotID[plot.id], node.isHot,
                  let host = eraHost(for: plot) ?? visiblePavilions(for: plot).first else { continue }
            let temperature = mood.slotTelemetry(plotID: plot.id)?.temperatureCelsius ?? node.temperatureCelsius ?? 0
            guard temperature > hottest else { continue }
            let roof = CityVoxelBuildings.roofAnchor(plot: plot, building: host)
            if let point = visible(IsoProjection.project(roof.x, roof.y, roof.z)) {
                hotRoof = point
                hottest = temperature
            }
        }
        let monster = visible(IsoProjection.project(kaiju.x, kaiju.y, 2))
        let golem = visible(CGPoint(x: titan.midX, y: titan.minY + titan.height * 0.22))
        if let hotRoof {
            let preferGolem = CityWeatherFX.lightningPrefersTitan(time: time)
            return (hotRoof, preferGolem ? golem ?? monster : monster ?? golem)
        }
        return (monster ?? golem, monster == nil ? nil : golem)
    }

    /// A crisp pixel-art moon: stepped halo, 1-pixel rim, a soft terminator
    /// and a few maria, drawn on a whole-pixel grid.
    private func drawSheetKey(context: inout GraphicsContext, size: CGSize, sample: CityPalette.Sample) {
        guard size.width >= 300, size.height >= 300 else { return }
        let ink = Self.mixed(CalmCityStyle.ink, CalmCityStyle.paper, min(1, sample.night * 1.4))
        let entries: [(String, RGB)] = [
            ("allocated", CalmCityStyle.coral),
            ("partly free", CalmCityStyle.marigold),
            ("available", CalmCityStyle.spruce),
            ("drained", CalmCityStyle.lavender),
        ]
        let mark: CGFloat = 5.5
        var right = size.width - 14
        let baseline = size.height - 16
        for (word, pigment) in entries.reversed() {
            let text = context.resolve(Text(word).font(Self.labelFont(size: 9.5, weight: .regular)).foregroundStyle(ink.color.opacity(0.62)))
            let measured = text.measure(in: CGSize(width: 160, height: 20))
            context.draw(text, at: CGPoint(x: right, y: baseline), anchor: .trailing)
            right -= measured.width + 4 + mark
            context.fill(
                Path(CGRect(x: right, y: baseline - mark / 2, width: mark, height: mark)),
                with: .color(pigment.color.opacity(0.92))
            )
            right -= 10
        }
    }

    private func drawPixelSun(context: inout GraphicsContext, size: CGSize, sample: CityPalette.Sample) {
        let diameter = min(size.width, size.height) * 0.064
        let position = Self.printedCelestialAnchor(arc: CityLighting.celestialPosition(palette: sample))
        let center = CGPoint(x: size.width * position.x, y: size.height * position.y)
        let pigment = Self.mixed(CalmCityStyle.sun, CalmCityStyle.coral, min(0.9, sample.tintAmount * 2.6))
        let step = max(2, (diameter / 12).rounded())
        context.fill(Self.pixelDiscPath(center: center, diameter: diameter, pixelSize: step), with: .color(pigment.color))
        let highlight = CGPoint(x: center.x - step, y: center.y - step)
        context.fill(Self.pixelDiscPath(center: highlight, diameter: diameter * 0.58, pixelSize: step),
                     with: .color(CalmCityStyle.paper.color.opacity(0.26)))
    }

    private func drawPixelMoon(context: inout GraphicsContext, center: CGPoint, diameter: CGFloat,
                               presence: Double, waxing: Bool) {
        let cells = 16
        let pixel = max(2, (diameter / CGFloat(cells)).rounded())
        let origin = CGPoint(x: (center.x / pixel).rounded() * pixel - CGFloat(cells / 2) * pixel,
                             y: (center.y / pixel).rounded() * pixel - CGFloat(cells / 2) * pixel)
        let r = CGFloat(cells) / 2
        func rect(_ i: Int, _ j: Int) -> CGRect {
            CGRect(x: origin.x + CGFloat(i) * pixel, y: origin.y + CGFloat(j) * pixel, width: pixel, height: pixel)
        }
        var halo = [Path(), Path()], rim = Path(), lit = Path(), shade = Path(), maria = Path(), glint = Path()
        let mare: Set<Int> = [5 * 16 + 9, 5 * 16 + 10, 6 * 16 + 10, 9 * 16 + 5, 9 * 16 + 6, 10 * 16 + 6,
                              11 * 16 + 10, 4 * 16 + 5, 12 * 16 + 7, 12 * 16 + 8]
        for j in -3..<(cells + 3) {
            for i in -3..<(cells + 3) {
                let dx = CGFloat(i) + 0.5 - r, dy = CGFloat(j) + 0.5 - r
                let d = (dx * dx + dy * dy).squareRoot()
                if d > r {
                    if d <= r + 1.5 { halo[0].addRect(rect(i, j)) } else if d <= r + 3 { halo[1].addRect(rect(i, j)) }
                    continue
                }
                if d > r - 1 {
                    rim.addRect(rect(i, j))
                } else if (waxing ? -dx : dx) > r * 0.52 - abs(dy) * 0.18 {
                    shade.addRect(rect(i, j))
                } else if mare.contains(j * 16 + i) {
                    maria.addRect(rect(i, j))
                } else if (j == 3 && (i == 6 || i == 7)) || (j == 4 && i == 4) {
                    glint.addRect(rect(i, j))
                } else {
                    lit.addRect(rect(i, j))
                }
            }
        }
        context.fill(halo[1], with: .color(Color(red: 0.78, green: 0.80, blue: 0.95).opacity(0.07 * presence)))
        context.fill(halo[0], with: .color(Color(red: 0.86, green: 0.87, blue: 0.97).opacity(0.14 * presence)))
        context.fill(lit, with: .color(Color(red: 0.96, green: 0.93, blue: 0.81).opacity(presence)))
        context.fill(maria, with: .color(Color(red: 0.84, green: 0.81, blue: 0.70).opacity(presence)))
        context.fill(shade, with: .color(Color(red: 0.74, green: 0.73, blue: 0.70).opacity(presence)))
        context.fill(rim, with: .color(Color(red: 0.82, green: 0.80, blue: 0.72).opacity(presence)))
        context.fill(glint, with: .color(Color(red: 1, green: 0.99, blue: 0.93).opacity(presence)))
    }

    private static func pixelDiscPath(center: CGPoint, diameter: CGFloat, pixelSize: CGFloat) -> Path {
        let step = max(2.0, pixelSize)
        let radius = diameter * 0.5
        let halfCells = max(1, Int((radius / step).rounded(.down)))
        var path = Path()
        for row in -halfCells...halfCells {
            let dy = (CGFloat(row) + 0.0) * step
            let sq = max(0, radius * radius - dy * dy)
            let spanSteps = Int((sq.squareRoot() / step).rounded())
            guard spanSteps > 0 else { continue }
            let halfW = min(radius, CGFloat(spanSteps) * step)
            let topY = center.y + dy - step * 0.5
            let clampedTop = max(center.y - radius, topY)
            let clampedBottom = min(center.y + radius, topY + step)
            guard clampedBottom > clampedTop else { continue }
            path.addRect(CGRect(
                x: center.x - halfW,
                y: clampedTop,
                width: halfW * 2,
                height: clampedBottom - clampedTop
            ))
        }
        return path
    }

    func drawBaseWorld(
        context: inout GraphicsContext,
        size: CGSize,
        sample: CityPalette.Sample,
        camera: CityCamera,
        band: ZoomBand,
        storm: Bool = false,
        roadCondition: CityRoadCondition? = nil
    ) {
        context.concatenate(
            CGAffineTransform(translationX: camera.translation.width, y: camera.translation.height)
                .scaledBy(x: camera.scale, y: camera.scale)
        )
        let plan = CityRenderPlan(
            scape: scape,
            staticPaths: staticPaths,
            camera: camera,
            size: size,
            band: band
        )
        context.withCGContext { cg in
            var drawing = cg
            CityGroundPlatePainter(scape: scape, staticPaths: staticPaths, roadCondition: roadCondition)
                .drawBaseWorld(context: &drawing, visibleRect: plan.visibleRect, sample: sample, band: band, storm: storm)
        }
    }

    /// The near rim hides the lower rock, but the deck can rise above the far rim.
    func clipCanyonDepth(_ context: inout GraphicsContext) {
        guard let canyon = staticPaths.canyon else { return }
        context.clip(to: canyon.depthClip)
    }

    func drawPowerChain(context: inout GraphicsContext, pose: SitePose, load: Double, time: TimeInterval) {
        guard pose.powered else { return }
        let socket = pose.tetherSocket, anchor = pose.site.powerAnchor
        let a = IsoProjection.project(socket.x, socket.y, socket.z)
        let b = IsoProjection.project(anchor.x, anchor.y, anchor.z)
        let core = Color(red: 0.39, green: 0.91, blue: 1)
        let links = max(2, Int(hypot(b.x - a.x, b.y - a.y) / 4.5))
        var strand = Path(), rings = Path(), pulses = Path()
        strand.move(to: a)
        strand.addLine(to: b)
        let phase = reduceMotion ? 0 : Int((time * (5 + 7 * load)).truncatingRemainder(dividingBy: 8))
        for i in 0...links {
            let t = CGFloat(i) / CGFloat(links)
            let x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t
            let width: CGFloat = i.isMultiple(of: 2) ? 3.9 : 2.25
            let link = CGRect(x: x - width / 2, y: y - 1.3, width: width, height: 2.6)
            rings.addRect(link)
            if ((i - phase) & 7) < 2 { pulses.addRect(link.insetBy(dx: 0.45, dy: 0.48)) }
        }
        context.stroke(strand, with: .color(core.opacity(0.16 + load * 0.16)), lineWidth: 9)
        context.stroke(strand, with: .color(CalmCityStyle.ink.color), lineWidth: 3.3)
        context.stroke(strand, with: .color(core.opacity(0.48 + 0.45 * load)), lineWidth: 1.1)
        context.fill(rings, with: .color(core.opacity(0.70 + 0.30 * load)))
        context.fill(pulses, with: .color(Color.white.opacity(0.82)))
        for end in [a, b] {
            let collar = CGRect(x: end.x - 3.4, y: end.y - 2.7, width: 6.8, height: 5.4)
            context.fill(Path(collar), with: .color(CalmCityStyle.ink.color))
            context.fill(Path(collar.insetBy(dx: 1.2, dy: 1.1)), with: .color(core))
        }
    }

    func drawCivicIsland(context: inout GraphicsContext, plot: CityPlot, pose: SitePose,
                         sample: CityPalette.Sample, time: TimeInterval, load: Double) {
        clipCanyonDepth(&context)
        if !pose.powered {
            let foot = pose.site.contactPoint
            CityPixelGrid.wash(&context, at: IsoProjection.project(foot.x, foot.y, pose.undersideZ),
                               rx: 21, ry: 10, color: Self.shadowInk.opacity(0.50))
        }
        let texels = CityVoxelProps.islandTexelsPerUnit
        let width = max(1, Int((plot.w * texels).rounded()))
        let depth = max(1, Int((plot.d * texels).rounded()))
        let variant = Self.byteHash(plot.id) & 7
        let surfaceZ = pose.deckZ
        let x = plot.x + plot.w / 2, y = plot.y + plot.d / 2
        let anchor = IsoProjection.project(x, y, surfaceZ)
        func stamp(_ context: inout GraphicsContext, key: String, at point: CGPoint,
                   extraLights: [CityPixelLight] = [], build: () -> CityVoxelStack) {
            drawVoxel(context: &context, key: key, at: point, surfaceZ: surfaceZ, scale: CityScale.islandScale,
                      extraLights: extraLights, build: build)
        }
        guard pose.powered else {
            let type = plot.civicArchetype
            stamp(&context, key: "island.talus.\(width).\(depth).\(variant).\(type.rawValue)", at: anchor) {
                CityVoxelProps.settledIsland(width: width, depth: depth, variant: variant, archetype: type)
            }
            return
        }
        let night = (sample.night * 16).rounded() / 16
        let spill = CityVoxelProps.chasmBounce(width: width, depth: depth, night: night)
        let era = runtimeEra(for: plot)
        let waterfall = pose.waterfall != nil
        stamp(&context, key: "island.slate.\(width).\(depth).\(variant).\(waterfall).e\(era.rawValue)", at: anchor, extraLights: spill) {
            CityVoxelProps.floatingIsland(width: width, depth: depth, variant: variant, waterfall: waterfall, era: era)
        }
        drawPowerChain(context: &context, pose: pose, load: load, time: time)
        CityVoxelProps.forEachIslandCrystal(width: width, depth: depth, variant: variant, waterfall: waterfall, era: era) { crystal in
            let p = crystal.glint
            let facet = IsoProjection.project(x + CGFloat(p.x) / texels, y + CGFloat(p.y) / texels, surfaceZ + CGFloat(p.z) / texels)
            CityWeatherFX.drawIslandCrystalGlow(context: &context, at: facet, load: load,
                                               time: reduceMotion ? 0 : time, era: era, crystalBlue: crystal.blue)
        }
        guard let fall = pose.waterfall else { return }
        let lip = IsoProjection.project(fall.lip.x, fall.lip.y, surfaceZ)
        let phase = reduceMotion ? 0 : Int((time * (1 + 1.4 * load) * 4).rounded(.down)) & 3
        let span = CityVoxelProps.islandSpillHalfWidth(depth: depth)
        let drop = fall.dropTexels
        stamp(&context, key: "island.waterfall.\(span).\(drop).\(phase)", at: lip) {
            CityVoxelProps.islandWaterfall(halfWidth: span, drop: drop, phase: phase)
        }
    }

}

extension CityRenderer {

    func drawTitanFallingLeaves(context: inout GraphicsContext, from canopy: CGPoint, progress: Double,
                                       sample: CityPalette.Sample) {
        for index in 0..<7 {
            let t = max(0, min(1, progress * 1.65 - Double(index) * 0.10))
            guard t > 0, t < 1 else { continue }
            let x = canopy.x + (CGFloat(index) - 3) * (2 + t * 3)
                + CGFloat(sin(t * .pi * 3 + Double(index))) * 4 * t
            let y = canopy.y + 34 * t
            let color = index.isMultiple(of: 2) ? CalmCityStyle.leaf : CalmCityStyle.spruce
            context.fill(Path(CGRect(x: x - 1, y: y - 0.7, width: 2, height: 1.4)),
                         with: .color(nightified(color, sample: sample).opacity(sin(t * .pi) * 0.9)))
        }
    }

    // MARK: - Works quarter and civic islands

    func worksChasmBounds() -> CGRect? { staticPaths.canyon?.rim }

    func isCivicRoadPoint(_ point: (CGFloat, CGFloat), chasm: CGRect?) -> Bool {
        Self.isCivicRoadPoint(point, chasm: chasm, gate: scape.worksGate)
    }

    nonisolated static func isCivicRoadPoint(_ point: (CGFloat, CGFloat), chasm: CGRect?, gate: CGPoint?) -> Bool {
        guard let chasm else { return false }
        if chasm.insetBy(dx: -0.5, dy: -0.5).contains(CGPoint(x: point.0, y: point.1)) {
            return true
        }
        if let gate, point.1 >= gate.y - 1.2, point.0 >= gate.x - 1.5 {
            return true
        }
        return false
    }

    nonisolated static let annexVents = [CGPoint(x: 4.6, y: 13.2), CGPoint(x: 7.4, y: 13.2)]

    func enqueueCivicMachinery(
        queue: inout CityLiveQueue,
        plot: CityPlot,
        phase: TimeInterval,
        sample: CityPalette.Sample,
        pose: SitePose
    ) {
        guard pose.powered, !power.brownout(plot.id) else { return }
        let load = min(1, plot.cpuFraction ?? 0)
        let archetype = plot.civicArchetype
        let islandSortKey = IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d) + 0.01
        if let bucket = plot.cpuBucket, bucket > 0 {
            let period: TimeInterval = 3.6 - 2.1 * load
            let silo = archetype.silo
            let stack = archetype.chimney ?? silo
            enqueueSmoke(
                queue: &queue,
                id: plot.id,
                x: plot.x + stack.x + stack.w / 2,
                y: plot.y + stack.y + stack.d / 2,
                z: pose.deckZ + stack.roofH,
                period: period,
                phase: phase,
                sample: sample,
                sortKeyOverride: islandSortKey
            )
            if bucket >= 3, archetype == .assembly {
                enqueueSmoke(
                    queue: &queue,
                    id: "\(plot.id)-silo",
                    x: plot.x + silo.x + silo.w / 2,
                    y: plot.y + silo.y + silo.d / 2,
                    z: pose.deckZ + silo.roofH,
                    period: period,
                    phase: phase,
                    sample: sample,
                    sortKeyOverride: islandSortKey
                )
            }
        }
        guard archetype == .assembly, plot.mode == .lit else { return }
        let angle = reduceMotion ? 0 : phase * 2 * .pi * (0.18 + 0.72 * load)
        let dx = 0.32 * CGFloat(cos(angle)), dy = 0.32 * CGFloat(sin(angle))
        for (i, vent) in Self.annexVents.enumerated() {
            let x = plot.x + vent.x, y = plot.y + vent.y, z = pose.deckZ + 2.5
            let p = IsoProjection.project(x, y, z)
            queue.enqueue(.init(
                id: "fan-\(plot.id)-\(i)",
                layer: .world,
                anchor: .init(x: x, y: y, z: z),
                sortKey: islandSortKey,
                box: .around(x: x, y: y, radius: 0.35, z0: z, z1: z + 0.2),
                screenBounds: CGRect(x: p.x - 4, y: p.y - 3, width: 8, height: 6)
            )) { ctx in
                var vane = Path()
                CityPixelGrid.detail.addLine(&vane, from: IsoProjection.project(x - dx, y - dy, z),
                                             to: IsoProjection.project(x + dx, y + dy, z))
                ctx.fill(vane, with: .color(outlineInk(sample)))
            }
        }
    }

    func enqueueWorksEntrance(queue: inout CityLiveQueue, gate: CGPoint, camera: CityCamera, band: ZoomBand,
                              sample: CityPalette.Sample, lighting: CityLighting.Sample, visibleRect: CGRect) {
        let x = gate.x, y = gate.y
        let p = IsoProjection.project(x, y)
        let bounds = CGRect(x: p.x - 32, y: p.y - 40, width: 75, height: 50)
        guard visibleRect.intersects(bounds) else { return }
        let build = {
            var stack = CityVoxelStack()
            for pier in CityPlacementResolver.worksGatePiers(gate: .zero) {
                stack.box(CityScale.texels(pier.minX), CityScale.texels(pier.minY), 0,
                          CityScale.texels(pier.width), CityScale.texels(pier.height), CityScale.texels(2.6), 0xAA7158)
            }
            stack.box(CityScale.texels(-1.6), CityScale.texels(-0.25), CityScale.texels(2.6),
                      CityScale.texels(3.2), CityScale.texels(0.5), CityScale.texels(0.4), 0x454D61)
            return stack
        }
        let caster = shadowPainter(lighting)
        queue.shadows.add { ctx in
            caster.drawVoxelShadow(context: &ctx, key: "works-gate", at: p, build: build)
        }
        let gateBox = CityWorldBox(x: x - 1.6, y: y - 0.25, w: 3.2, d: 0.5, z0: 0, z1: 3.0)
        let sign = IsoProjection.project(x, y + 0.25, 2.8)
        let gateHitBounds = band == .province ? gateBox.projectedBounds : gateBox.projectedBounds.union(
            CGRect(x: sign.x - 22 / camera.scale, y: sign.y - 7 / camera.scale,
                   width: 44 / camera.scale, height: 14 / camera.scale)
        )
        queue.enqueue(.init(id: "works-gate", layer: .world, anchor: .init(x: x, y: y, z: 0),
                            sortKey: IsoProjection.sortKey(x: x, y: y),
                            box: gateBox, screenBounds: bounds, projectedVisualBounds: gateHitBounds,
                            hitTarget: .worksGate, minimumHitRadius: 5)) { ctx in
            drawVoxel(context: &ctx, key: "works-gate", at: p, build: build)
            if band != .province {
                let anchor = IsoProjection.project(x, y + 0.25, 2.8)
                var sign = ctx
                sign.concatenate(CGAffineTransform(translationX: anchor.x, y: anchor.y)
                    .scaledBy(x: 1 / camera.scale, y: 1 / camera.scale))
                let label = sign.resolve(Text("WORKS").font(.caption2.monospaced().weight(.bold)).foregroundStyle(nightified(CalmCityStyle.ink, sample: sample)))
                let size = label.measure(in: CGSize(width: 90, height: 24))
                let plate = CGRect(x: -size.width / 2 - 2, y: -size.height / 2, width: size.width + 4, height: size.height)
                sign.fill(Path(roundedRect: plate, cornerRadius: 2), with: .color(nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.7)))
                sign.draw(label, at: .zero, anchor: .center)
            }
        }
    }

    func drawSearchlight(
        context: inout GraphicsContext,
        roof: CityWorldAnchor,
        angle: Angle,
        target: CGPoint?,
        visibleRect: CGRect,
        cameraScale: CGFloat,
        sample: CityPalette.Sample
    ) {
        let apex = IsoProjection.project(roof.x, roof.y, roof.z)
        guard CityRenderPolicies.shouldDrawSearchlight(apex: apex, in: visibleRect) else { return }

        let geometry = CityRenderPolicies.searchlightGeometry(apex: apex, angle: angle, cameraScale: cameraScale, target: target)
        let teal = Color(red: 0.31, green: 0.89, blue: 0.76)
        let nightBoost = 0.35 + 0.65 * sample.night
        let grid = CityPixelGrid(pitch: max(CityPixelGrid.texel * 2,
                                           ceil(1 / (max(0.01, cameraScale) * CityPixelGrid.texel)) * CityPixelGrid.texel))
        let width = CGVector(dx: geometry.left.x - geometry.tip.x, dy: geometry.left.y - geometry.tip.y)
        grid.fillShaft(&context, from: apex, to: geometry.tip, near: .zero, far: width,
                       color: teal, bands: [0.21, 0.15, 0.095, 0.045].map { $0 * nightBoost })
        let core = CGVector(dx: width.dx * 0.45, dy: width.dy * 0.45)
        grid.fillShaft(&context, from: apex, to: geometry.tip, near: .zero, far: core,
                       color: Color(red: 0.62, green: 0.97, blue: 0.88),
                       bands: [0.27, 0.17, 0.09, 0.025].map { $0 * nightBoost })
        var spine = Path()
        let reach = CGPoint(x: apex.x + (geometry.tip.x - apex.x) * 0.49,
                            y: apex.y + (geometry.tip.y - apex.y) * 0.49)
        grid.addLine(&spine, from: apex, to: reach, dash: 5, gap: 2)
        context.fill(spine, with: .color(CalmCityStyle.paper.color.opacity(0.32 * nightBoost)))

    }
}

struct CitySearchlightGeometry {
    let tip: CGPoint
    let left: CGPoint
    let right: CGPoint
    let screenLength: CGFloat
    let screenHalfWidth: CGFloat
}

extension CityRenderPolicies {
    static let searchlightMaximumScreenLength: CGFloat = 80
    static let searchlightMaximumScreenHalfWidth: CGFloat = 5.5

    static func searchlightGeometry(apex: CGPoint, angle: Angle, cameraScale: CGFloat,
                                    target: CGPoint? = nil) -> CitySearchlightGeometry {
        let radians = angle.radians
        let dx = CGFloat(cos(radians))
        let dy = CGFloat(sin(radians))
        let origin = IsoProjection.project(0, 0, 0)
        let baseTip = IsoProjection.project(dx * 26, dy * 26, 6)
        let baseLeft = IsoProjection.project(dx * 26 - dy * 1.5, dy * 26 + dx * 1.5, 6)
        var tipOffset = CGSize(width: baseTip.x - origin.x, height: baseTip.y - origin.y)
        var halfWidthOffset = CGSize(width: baseLeft.x - baseTip.x, height: baseLeft.y - baseTip.y)
        let baseLength = hypot(tipOffset.width, tipOffset.height)
        let baseHalfWidth = hypot(halfWidthOffset.width, halfWidthOffset.height)
        let scale = max(cameraScale, 0.000_001)
        var length = min(baseLength, searchlightMaximumScreenLength / scale)
        let halfWidth = min(baseHalfWidth, searchlightMaximumScreenHalfWidth / scale)
        if let target {
            let tx = target.x - apex.x, ty = target.y - apex.y
            let reach = hypot(tx, ty)
            if reach > 0.01 {
                length = min(length, reach)
                tipOffset = CGSize(width: tx * baseLength / reach, height: ty * baseLength / reach)
                halfWidthOffset = CGSize(width: -ty * baseHalfWidth / reach, height: tx * baseHalfWidth / reach)
            }
        }
        let cappedTipOffset = CGSize(width: tipOffset.width * length / baseLength, height: tipOffset.height * length / baseLength)
        let cappedHalfWidthOffset = CGSize(width: halfWidthOffset.width * halfWidth / baseHalfWidth,
                                           height: halfWidthOffset.height * halfWidth / baseHalfWidth)
        let tip = CGPoint(x: apex.x + cappedTipOffset.width, y: apex.y + cappedTipOffset.height)

        return CitySearchlightGeometry(
            tip: tip,
            left: CGPoint(x: tip.x + cappedHalfWidthOffset.width, y: tip.y + cappedHalfWidthOffset.height),
            right: CGPoint(x: tip.x - cappedHalfWidthOffset.width, y: tip.y - cappedHalfWidthOffset.height),
            screenLength: length * scale,
            screenHalfWidth: halfWidth * scale
        )
    }

    static func shouldDrawSearchlight(apex: CGPoint, in visibleWorldRect: CGRect) -> Bool {
        visibleWorldRect.contains(apex)
    }

}

// MARK: - Golem terrace


extension CityRenderer {
    func enqueueGolemDeck(queue: inout CityLiveQueue, caster: CityRenderer, center: CGPoint, visible: CGRect) {
        let footprint = CityVoxelGolemTerrace.deckFootprint(center: center)
        let deckZ = CityVoxelGolemTerrace.deckZ
        let deck = CityWorldBox(x: footprint.minX, y: footprint.minY, w: footprint.width,
                                d: footprint.height, z1: deckZ)
        guard visible.intersects(deck.projectedBounds.insetBy(dx: -4, dy: -4)) else { return }
        let anchor = IsoProjection.project(center.x, center.y)
        let key = CityVoxelGolemTerrace.receiverID
        let scale = CityVoxelGolemTerrace.deckScale
        let shadows = queue.shadows
        shadows.add { ctx in
            caster.drawVoxelShadow(context: &ctx, key: key, at: anchor, scale: scale, build: CityVoxelGolemTerrace.deck)
        }
        queue.enqueue(CitySceneEntity(id: key, sortKey: deck.centroidKey, box: deck)) { [self] ctx in
            drawVoxel(context: &ctx, key: key, at: anchor, scale: scale, nearbyLights: false,
                      build: CityVoxelGolemTerrace.deck)
            var receiver = ctx
            receiver.clip(to: CityVoxelGolemTerrace.deckSurface(center: center))
            shadows.drawSurface(key, in: &receiver)
        }
    }

    func enqueueGolemTerrace(queue: inout CityLiveQueue, caster: CityRenderer,
                             frame f: CityFantasyFrame.Golem, visible: CGRect, date: Date,
                             titanAnchor: CGPoint, wake: Double, winking: Bool,
                             titanVisible: Bool, history: CityCreaturePresentation, birdsActive: Bool,
                             panicSources: [CGPoint], panicElapsed: TimeInterval?) {
        let defending = f.ward > 0
        let healthy = f.runes > 0 && !defending
        let now = date.timeIntervalSinceReferenceDate
        let time = reduceMotion ? 0 : now
        let transition = history.golem(ward: defending, healthy: healthy, now: now, still: reduceMotion)
        guard titanVisible, defending || healthy || f.birds > 0 else { return }
        // The director's rest center keeps the terrace founded while the
        // shoulder and head articulate. Only the birds follow the posed pivot.
        let x = f.center.x, y = f.center.y
        let groundZ = CityVoxelGolemTerrace.deckZ
        let shadowReceiver = CityVoxelGolemTerrace.receiverID

        if defending {
            for (index, offset) in CityVoxelGolemTerrace.stones.enumerated() {
                let stage = CityVoxelGolemTerrace.stage(stone: index, rise: transition.rise)
                guard stage > 0 else { continue }
                let px = x + offset.x, py = y + offset.y
                let point = IsoProjection.project(px, py, groundZ)
                guard visible.insetBy(dx: -13, dy: -35).contains(point) else { continue }
                let angle = index == 0 || index == 3 ? 15 : index == 2 ? 1 : 0
                let scale = CityVoxelGolemTerrace.detailScale
                let height = CityScale.world(CityVoxelGolemTerrace.exposedHeight(stone: index, stage: stage)) * scale
                let key = "golem.stone.\(index).\(stage)"
                let build = { CityVoxelGolemTerrace.runestone(stone: index, stage: stage) }
                queue.shadows.add(on: shadowReceiver) { ctx in
                    caster.drawVoxelShadow(context: &ctx, key: key, at: point, angle: angle, scale: scale, build: build)
                }
                queue.add(box: .around(x: px, y: py, radius: CityScale.world(20) * scale, z0: groundZ, z1: groundZ + height),
                          screenBounds: nil, priority: IsoProjection.sortKey(x: px, y: py)) { [self] ctx in
                    drawVoxel(context: &ctx, key: key, at: point, angle: angle, surfaceZ: groundZ, scale: scale,
                              nearbyLights: false, build: build)
                }
            }
            if transition.rise > 0.12 {
                let phase = CGFloat(time.truncatingRemainder(dividingBy: 2 * .pi / 0.76)) * 0.76
                for index in 0..<7 {
                    let a = phase + CGFloat(index) * 2.39996
                    let radius = 8.8 + CGFloat(index % 3) * 2.1
                    let px = x + cos(a) * radius, py = y + sin(a) * radius * 0.78
                    let z = groundZ + CGFloat(transition.rise) * (2.0 + CGFloat(index % 4) + 0.7 * sin(a * 2))
                    let point = IsoProjection.project(px, py, z)
                    guard visible.insetBy(dx: -8, dy: -8).contains(point) else { continue }
                    let variant = index % 3
                    let angle = index * 5 & 15
                    let scale = CityVoxelGolemTerrace.detailScale
                    let key = "golem.shard.\(variant)"
                    let build = { CityVoxelGolemTerrace.shard(variant: variant) }
                    let elevation = Int(((z - groundZ) * CityScale.groundTexelsPerWorldUnit / scale / 8).rounded()) * 8
                    queue.shadows.add(on: shadowReceiver) { ctx in
                        caster.drawVoxelShadow(context: &ctx, key: key, at: IsoProjection.project(px, py, groundZ),
                                               angle: angle, scale: scale, elevation: elevation, build: build)
                    }
                    queue.add(box: .around(x: px, y: py, radius: 0.6, z0: z, z1: z + 1),
                              screenBounds: nil, priority: IsoProjection.sortKey(x: px, y: py)) { [self] ctx in
                        drawVoxel(context: &ctx, key: key, at: point, angle: angle, surfaceZ: z, scale: scale,
                                  nearbyLights: false, build: build)
                    }
                }
            }
        }

        if healthy {
            for (index, offset) in CityVoxelGolemTerrace.beds.enumerated() {
                let px = x + offset.x, py = y + offset.y
                let point = IsoProjection.project(px, py, groundZ)
                guard visible.insetBy(dx: -8, dy: -12).contains(point) else { continue }
                let variant = index % 3
                let stage = transition.bloom >= 1 ? 2 : min(2, max(0, Int(transition.bloom * 3 - Double(index % 4) * 0.21)))
                let angle = index * 3 & 15
                let key = "golem.wildflowers.\(variant).\(stage)"
                let scale = CityVoxelGolemTerrace.flowerScale
                let build = { CityVoxelGolemTerrace.flowers(variant: variant, stage: stage) }
                queue.shadows.add(on: shadowReceiver) { ctx in
                    caster.drawVoxelShadow(context: &ctx, key: key, at: point, angle: angle, scale: scale, build: build)
                }
                queue.add(box: .around(x: px, y: py, radius: CityScale.world(19) * scale, z0: groundZ,
                                       z1: groundZ + CityVoxelGolemTerrace.flowerHeight),
                          screenBounds: nil, priority: IsoProjection.sortKey(x: px, y: py)) { [self] ctx in
                    drawVoxel(context: &ctx, key: key, at: point, angle: angle, surfaceZ: groundZ, scale: scale, build: build)
                }
            }
        }
        let perchWorld = f.center
        let perchPivot = titanAnchor
        guard visible.insetBy(dx: -95, dy: -120).contains(perchPivot) else { return }
        let startle = reduceMotion ? 0 : Self.panicWave(elapsed: panicElapsed, duration: 5)
        let panic = startle > 0 ? Self.wildlifePanic(at: perchWorld, sources: panicSources, radius: 100) : nil
        let flight = startle * (panic?.strength ?? 0)
        let birds = defending && birdsActive && flight > 0 ? 2 : f.birds
        guard birds > 0 || healthy else { return }
        let night = voxelFrame?.sample.night ?? 0
        let extent = perchWorld.x + perchWorld.y
        queue.enqueue(CitySceneEntity(id: "fantasy-golem-life", layer: .aerial,
                                      anchor: CityWorldAnchor(x: x, y: y, z: 0), sortKey: extent + 0.5)) { [self] ctx in
            if birds > 0 {
                let perches = CityVoxelTitan.shoulderPerches(at: perchPivot, wake: wake, winking: winking)
                for (index, perch) in perches.prefix(birds).enumerated() {
                    if let panic, flight > 0 {
                        let heading = panic.heading + (index == 0 ? -0.36 : 0.36)
                        let distance = flight * (10 + 2 * CGFloat(index))
                        let point = IsoProjection.project(perchWorld.x + cos(heading) * distance,
                                                          perchWorld.y + sin(heading) * distance, groundZ + flight * 7)
                        let anchor = CGPoint(x: perch.x + point.x - perchPivot.x, y: perch.y + point.y - perchPivot.y)
                        let beat = (Int(time * 11) + index) & 3
                        drawVoxel(context: &ctx, key: "kaiju.wood-bird.\(beat)", at: anchor,
                                  angle: CityVoxelStack.angleStep(heading: heading), scale: 0.8, nearbyLights: false) {
                            CityKaijuVignetteFX.bird(beat: beat)
                        }
                    } else {
                        let peck = !reduceMotion && (Int(time * 1.3 + Double(index) * 1.7) % 5 == 0) ? 1 : 0
                        drawVoxel(context: &ctx, key: CityVoxelFantasy.birdKey(beat: peck), at: perch,
                                  angle: index == 0 ? 3 : 13, scale: 0.8, nearbyLights: false) {
                            CityVoxelFantasy.bird(beat: peck)
                        }
                    }
                }
            }
            guard healthy, transition.bloom > 0, voxelFrame?.policy.wet != true else { return }
            var pollen = Path(), fireflies = Path()
            let cycle = CGFloat((time * 0.24).truncatingRemainder(dividingBy: 1))
            for (index, bed) in CityVoxelGolemTerrace.beds.enumerated() {
                let u = (cycle + CGFloat(index) * 0.617).truncatingRemainder(dividingBy: 1)
                guard u > 0.10, u < 0.90 else { continue }
                let phase = u * 2 * .pi + CGFloat(index)
                let height = CityVoxelGolemTerrace.flowerHeight
                let point = IsoProjection.project(x + bed.x + sin(phase) * 0.48, y + bed.y + u * 0.54,
                                                  groundZ + height * (0.72 + 2.6 * u))
                if night > 0.45 && (index % 2 == 0 || sin(phase) > 0) {
                    CityFantasyFX.addTexel(&fireflies, point, 2)
                } else {
                    CityFantasyFX.addTexel(&pollen, point, u < 0.52 ? 6 : 4)
                }
            }
            CityFantasyFX.fill(&ctx, pollen, 0xFFDC9B, (0.68 - 0.24 * night) * transition.bloom)
            CityFantasyFX.fill(&ctx, fireflies, 0xD9F49C, (0.52 + 0.42 * night) * transition.bloom)
        }
    }
}

// MARK: - Forest guardian


extension CityRenderer {
    func drawKaijuStride(context: inout GraphicsContext, history: CityCreaturePresentation,
                         now: TimeInterval, visible: CGRect) {
        guard !reduceMotion else { return }
        let bounds = visible.insetBy(dx: -32, dy: -24)
        for print in history.prints {
            let age = now - print.at
            let center = IsoProjection.project(print.point.x, print.point.y, 0.015)
            guard bounds.contains(center) else { continue }
            var stamp = context
            stamp.translateBy(x: center.x, y: center.y)
            let darkness = max(0, 1 - age / CityCreaturePresentation.trailDuration)
            stamp.fill(print.heading < 0 ? CityKaijuVignetteFX.leftPrint : CityKaijuVignetteFX.rightPrint,
                       with: .color(CityFantasyFX.color(0x413E35).opacity(0.22 * darkness)))
            if age < 0.82, voxelFrame?.policy.wet != true {
                CityKaijuVignetteFX.drawDust(context: &context, foot: print, age: age / 0.82)
            }
        }
    }

    func enqueueForestFlock(queue: inout CityLiveQueue, directives: CityWorldDirectives,
                            history: CityCreaturePresentation, now: TimeInterval, visible: CGRect) {
        guard !reduceMotion, let seconds = directives.panicElapsed, (0..<2.6).contains(seconds), let source = directives.panicSources.first else { return }
        let trees = history.flushingTrees(near: source, startedAt: now - seconds, woods: staticPaths.forest)
        let bounds = visible.insetBy(dx: -8, dy: -8)
        for (treeIndex, tree) in trees.enumerated() {
            let dx = tree.x - source.x, dy = tree.y - source.y
            let heading = atan2(dy, dx)
            let canopy = staticPaths.forestSurfaceZ(tree) + CityVoxelTree.model(for: tree).height(tree) * 0.89
            for bird in 0..<2 {
                let elapsed = seconds - Double(treeIndex) * 0.15 - Double(bird) * 0.18
                guard elapsed >= 0, elapsed < 2.05 else { continue }
                let u = CGFloat(elapsed / 2.05)
                let spread = CGFloat(treeIndex) * 0.18 + (bird == 0 ? -0.44 : 0.50)
                let angle = heading + spread
                let distance = 0.7 + u * (12 + CGFloat(bird * 3))
                let x = tree.x + cos(angle) * distance, y = tree.y + sin(angle) * distance
                let z = canopy + (1 - (1 - u) * (1 - u)) * (8 + CGFloat(bird) * 2)
                let point = IsoProjection.project(x, y, z)
                guard bounds.contains(point) else { continue }
                let beat = (Int(elapsed * 12) + bird + treeIndex) & 3
                let facing = CityVoxelStack.angleStep(heading: angle)
                let alpha = min(1, elapsed * 10, (2.05 - elapsed) * 3)
                queue.enqueue(CitySceneEntity(id: "forest.flushed-bird.\(treeIndex).\(bird)", layer: .aerial,
                                               anchor: CityWorldAnchor(x: x, y: y, z: z), sortKey: x + y)) { [self] ctx in
                    var draw = ctx
                    draw.opacity *= alpha
                    drawVoxel(context: &draw, key: "kaiju.wood-bird.\(beat)", at: point, angle: facing,
                              surfaceZ: z, scale: 0.8, nearbyLights: false) { CityKaijuVignetteFX.bird(beat: beat) }
                }
            }
        }
    }
}

enum CityKaijuVignetteFX {
    static let leftPrint = footprint(swapped: true)
    static let rightPrint = footprint(swapped: false)

    private static func footprint(swapped: Bool) -> Path {
        let scale = CityScale.kaijuScale / CityScale.groundTexelsPerWorldUnit
        func projected(_ x: Int, _ y: Int) -> CGPoint {
            let a = CGFloat(swapped ? y : x) * scale, b = CGFloat(swapped ? x : y) * scale
            return CGPoint(x: (a - b) * IsoProjection.s, y: (a + b) * IsoProjection.fy)
        }
        var path = Path()
        path.move(to: projected(-5, -4))
        path.addLine(to: projected(0, -8))
        path.addLine(to: projected(12, -8))
        path.addLine(to: projected(17, -4))
        path.addLine(to: projected(17, 4))
        path.addLine(to: projected(12, 8))
        path.addLine(to: projected(0, 7))
        path.addLine(to: projected(-5, 4))
        path.closeSubpath()
        for lane in [-6, 0, 6] {
            let tip = lane == 0 ? 25 : 22
            path.move(to: projected(14, lane - 2))
            path.addLine(to: projected(tip - 4, lane - 2))
            path.addLine(to: projected(tip, lane))
            path.addLine(to: projected(tip - 4, lane + 2))
            path.addLine(to: projected(14, lane + 2))
            path.closeSubpath()
        }
        return path
    }

    static func drawDust(context: inout GraphicsContext, foot: CityCreaturePresentation.Print, age: Double) {
        let u = CGFloat(age)
        let travel = 0.7 + 1.7 * u
        let sign: CGFloat = foot.heading < 0 ? 1 : -1
        let toe = IsoProjection.project(foot.point.x + (sign > 0 ? 0.45 : 3.1),
                                        foot.point.y + (sign > 0 ? 3.1 : 0.45))
        var body = Path(), fringe = Path()
        for i in 0..<10 {
            let a = CGFloat(i) * 2.39996
            let size = 8 + CGFloat(i * 7 % 5) + 9 * u
            let x = toe.x + sign * (2 + 4 * u) + cos(a) * (2 + 2.7 * travel)
            let y = toe.y + sin(a) * (1.1 + travel) - u * CGFloat(4 + i % 4 * 2)
            let point = CGPoint(x: x, y: y)
            CityFantasyFX.addBillow(&body, point, size)
            CityFantasyFX.addBillow(&fringe, CGPoint(x: x - 0.8, y: y - 0.9), size * 0.65)
        }
        let fade = min(1, age * 10) * pow(1 - age, 1.25)
        CityFantasyFX.fill(&context, body, 0xA39477, fade * 0.56)
        CityFantasyFX.fill(&context, fringe, 0xD4C1A0, fade * 0.42)
    }

    static func bird(beat: Int) -> CityVoxelStack {
        let rise = beat == 0 ? 3 : beat == 2 ? -2 : 0
        var stack = CityVoxelStack()
        stack.box(-3, -1, 1, 7, 2, 2, 0x535D6C)
        stack.box(1, -1, 2, 3, 2, 2, 0x9D9F96)
        stack.box(-6, -1, 2, 3, 2, 1, 0x555A65)
        for side in [-1, 1] {
            stack.box(-2, side < 0 ? -4 : 1, 2, 4, 3, 2, 0x787D80)
            stack.box(-3, side < 0 ? -8 : 4, 2 + rise, 4, 4, 2, 0x4C5969)
        }
        return stack
    }

    /// Embers peel up and out of the ray into the sky instead of following
    /// the straight beam's width. The static reduced-motion silhouette keeps
    /// only the beam itself.
    static func drawSkySparks(context: inout GraphicsContext, from: CGPoint, to: CGPoint,
                              time: TimeInterval, strength: Double) {
        guard strength > 0.10 else { return }
        let dx = to.x - from.x, dy = to.y - from.y
        let length = hypot(dx, dy)
        guard length > 12 else { return }
        let nx = -dy / length, ny = dx / length
        let t = CGFloat((time * 0.92).truncatingRemainder(dividingBy: 1))
        var core = Path(), trail = Path()
        for i in 0..<15 {
            let seed = CGFloat(i)
            let u = (t + seed * 0.618).truncatingRemainder(dividingBy: 1)
            guard u > 0.08, u < 0.93 else { continue }
            let along = 0.34 + CGFloat(i * 19 % 17) * 0.038 + 0.24 * u
            let side = (i.isMultiple(of: 2) ? 1 : -1) * (5 + 36 * u * u)
            let x = from.x + dx * along + nx * side
            let y = from.y + dy * along + ny * side - u * (16 + CGFloat(i % 5) * 9)
            let size: CGFloat = i % 4 == 0 ? 10 : 6
            CityFantasyFX.addTexel(&core, CGPoint(x: x, y: y), size)
            CityFantasyFX.addTexel(&trail, CGPoint(x: x - nx * side * 0.10, y: y + 2.5), size * 0.62)
            if i % 3 == 0 {
                CityFantasyFX.addTexel(&trail, CGPoint(x: x - nx * side * 0.17, y: y + 4.5), size * 0.45)
            }
        }
        CityFantasyFX.fill(&context, trail, 0x3AC9E8, strength * 0.60)
        CityFantasyFX.fill(&context, core, 0xB9FCFF, strength * 0.90)
    }
}

extension CityRenderer {
    struct WildlifePanic {
        let heading: CGFloat
        let strength: CGFloat
    }

    /// The nearest local disturbance sets an outward heading and a soft
    /// distance falloff. A shared clock makes all colonies break together.
    nonisolated static func wildlifePanic(at point: CGPoint, sources: [CGPoint], radius: CGFloat) -> WildlifePanic? {
        var nearest = radius * radius
        var heading: CGFloat?
        for source in sources {
            let dx = point.x - source.x, dy = point.y - source.y
            let squared = dx * dx + dy * dy
            guard squared < nearest else { continue }
            nearest = squared
            heading = atan2(dy, dx)
        }
        guard let heading else { return nil }
        return WildlifePanic(heading: heading, strength: 1 - nearest.squareRoot() / radius)
    }

    nonisolated static func panicWave(elapsed: TimeInterval?, duration: TimeInterval) -> CGFloat {
        guard let elapsed, elapsed >= 0, elapsed < duration else { return 0 }
        return CGFloat(min(1, elapsed * 5, (duration - elapsed) / (duration * 0.60)))
    }
}

/// Crisp texel-grid FX for the Wave 8 fantasy vignettes. Every particle is a
/// whole number of ground texels (1/36 world unit) snapped to that grid, so
/// motes, sparks and emotes read as pixel art at any camera zoom.
enum CityFantasyFX {
    static let texel = CityPixelGrid.texel

    static func color(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }

    static func snap(_ value: CGFloat) -> CGFloat { CityPixelGrid.native.snap(value) }

    /// Adds a `size`-texel square centered on `point`, snapped to the grid.
    static func addTexel(_ path: inout Path, _ point: CGPoint, _ size: CGFloat = 1) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let side = size * texel
        path.addRect(CityPixelGrid.native.rect(point.x - side / 2, point.y - side / 2, side, side))
    }

    /// Seven stepped rows with asymmetric lobes, not a scaled-up texel.
    /// Size is the requested diameter in native ground texels.
    static func addBillow(_ path: inout Path, _ point: CGPoint, _ size: CGFloat) {
        let pitch = max(1, (size / 8).rounded()) * texel
        let x = snap(point.x), y = snap(point.y)
        func strip(_ start: Int, _ row: Int, _ width: Int, _ height: Int = 1) {
            path.addRect(CGRect(x: x + CGFloat(start) * pitch, y: y + CGFloat(row) * pitch,
                                width: CGFloat(width) * pitch, height: CGFloat(height) * pitch))
        }
        strip(-1, -3, 3)
        strip(-2, -2, 5)
        strip(-4, -1, 7)
        strip(-4, 0, 8, 2)
        strip(-3, 2, 6)
        strip(-2, 3, 2)
    }

    static func addThread(_ path: inout Path, from a: CGPoint, to b: CGPoint) {
        CityPixelGrid.native.addLine(&path, from: a, to: b)
    }

    static func fill(_ context: inout GraphicsContext, _ path: Path, _ hex: UInt32, _ alpha: Double) {
        guard alpha > 0.02, !path.isEmpty else { return }
        context.fill(path, with: .color(color(hex).opacity(min(1, alpha))))
    }

    /// Three wind speeds give the airborne coals parallax without a particle store.
    static func drawEmberFall(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let pixel = max(1, (size.height / 780).rounded())
        var glow = Path(), fire = Path(), ash = Path()
        let count = min(320, Int(size.width * size.height / 6_000))
        for i in 0..<count {
            let t = CGFloat(time) * (0.022 + CGFloat(i % 3) * 0.014)
            let u = CGFloat(i * 137 % 223) / 223 + t
            let v = CGFloat(i * 83 % 227) / 227 + t * 0.39
            let x = (u - floor(u)) * size.width
            let y = (v - floor(v)) * size.height + sin(t * 23 + CGFloat(i)) * 8
            let box = CGRect(x: (x / pixel).rounded() * pixel, y: (y / pixel).rounded() * pixel,
                             width: pixel * (i % 5 == 0 ? 2 : 1), height: pixel)
            if i % 3 == 0 {
                ash.addRect(box)
            } else {
                glow.addRect(box.insetBy(dx: -pixel, dy: -pixel))
                fire.addRect(box)
            }
        }
        fill(&context, ash, 0x211D2B, 0.62)
        fill(&context, glow, 0xFF5929, 0.25)
        fill(&context, fire, 0xFFB04A, 0.95)
    }

    // MARK: Emotes

    enum Glyph {
        case question, alarm, wonder, heart, spark, clock, coffee, reservation, dependency

        init?(emoteKey: String) {
            switch emoteKey {
            case "emote.question": self = .question
            case "emote.alarm": self = .alarm
            case "emote.wonder": self = .wonder
            case "emote.heart": self = .heart
            case "emote.spark": self = .spark
            case "emote.clock": self = .clock
            case "emote.coffee": self = .coffee
            case "emote.reservation": self = .reservation
            case "emote.dependency": self = .dependency
            default: return nil
            }
        }

        var rows: [String] {
            switch self {
            case .question: [".###.", "...#.", "..#..", ".....", "..#.."]
            case .alarm: ["..#..", "..#..", "..#..", ".....", "..#.."]
            case .wonder: ["..#..", "..#..", ".#.#.", "..#..", "..#.."]
            case .heart: [".#.#.", "#####", "#####", ".###.", "..#.."]
            case .spark: ["..#..", "..#..", "#####", "..#..", "..#.."]
            case .clock: [".###.", "#.#.#", "#.###", "#...#", ".###."]
            case .coffee: [".#.#.", ".....", "#####", "#..##", "###.."]
            case .reservation: [".#.#.", "#####", "#.#.#", "#####", ".#.#."]
            case .dependency: ["##...", "###..", "..#..", "..###", "...##"]
            }
        }

        var ink: UInt32 {
            switch self {
            case .question: 0x1F8FA8
            case .alarm: 0xD8433A
            case .wonder: 0x8A55D6
            case .heart: 0xCB345E
            case .spark: 0xBF781C
            case .clock: 0x4A5483
            case .coffee: 0x94522C
            case .reservation: 0xB95024
            case .dependency: 0x28785E
            }
        }
    }

    /// A tiny pixel speech bubble. `anchor` is the tail tip above the actor.
    static func drawGlyphEmote(_ glyph: Glyph, context: inout GraphicsContext, at anchor: CGPoint,
                               opacity: Double, scale: CGFloat) {
        let b = texel * max(1, (1.75 * scale).rounded())
        let left = snap(anchor.x - 4.5 * b), top = snap(anchor.y - 9 * b)
        func cell(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 1, _ h: CGFloat = 1) -> CGRect {
            CGRect(x: left + x * b, y: top + y * b, width: w * b, height: h * b)
        }
        var outline = Path(), paper = Path(), mark = Path()
        outline.addRect(cell(1, 0, 7, 8))
        outline.addRect(cell(0, 1, 9, 6))
        outline.addRect(cell(4, 8))
        paper.addRect(cell(1, 1, 7, 6))
        let centerOffset = (b / (2 * texel)).rounded(.down) * texel
        for (row, line) in glyph.rows.enumerated() {
            for (column, char) in line.enumerated() where char == "#" {
                mark.addRect(cell(CGFloat(2 + column), CGFloat(1 + row)).offsetBy(dx: 0, dy: centerOffset))
            }
        }
        var canvas = context
        canvas.opacity *= opacity
        canvas.fill(outline, with: .color(color(0x211E30)))
        canvas.fill(paper, with: .color(color(0xFFF8E6)))
        canvas.fill(mark, with: .color(color(glyph.ink)))
    }

    // MARK: Particles

    static func drawPoof(context: inout GraphicsContext, at foot: CGPoint, progress: Double, seed: Int) {
        let p = CGFloat(min(max(progress, 0), 1))
        guard p < 1 else { return }
        var light = Path(), dark = Path()
        for index in 0..<7 {
            let a = CGFloat(index) / 7 * 2 * .pi + CGFloat(seed) * 0.7
            let spread = 0.6 + 2.4 * p
            let center = CGPoint(x: foot.x + cos(a) * spread * 1.4,
                                 y: foot.y - 2.2 - p * 2.6 + sin(a) * spread * 0.7)
            let size: CGFloat = p < 0.5 ? 3 : 2
            addTexel(&light, center, size)
            addTexel(&dark, CGPoint(x: center.x + texel, y: center.y + texel * size * 0.5), 1)
        }
        fill(&context, light, 0xD9D2E6, Double(1 - p) * 0.9)
        fill(&context, dark, 0x8E86A6, Double(1 - p) * 0.8)
    }

    static func drawSparkBurst(context: inout GraphicsContext, center: CGPoint, progress: Double) {
        let p = CGFloat(min(max(progress, 0), 1))
        guard p < 1 else { return }
        var warm = Path(), violet = Path(), dust = Path()
        for index in 0..<16 {
            let a = CGFloat(index) / 16 * 2 * .pi + 0.2
            let reach = (0.6 + CGFloat(index % 3) * 0.35) * 2.4 * p
            let height = 4 * p * (1 - p) * (1.2 + CGFloat(index % 4) * 0.3)
            let point = IsoProjection.project(center.x + cos(a) * reach, center.y + sin(a) * reach, height)
            if index % 3 == 0 { addTexel(&violet, point, index % 4 == 0 ? 2 : 1) } else { addTexel(&warm, point, index % 4 == 0 ? 2 : 1) }
        }
        for index in 0..<12 {
            let a = CGFloat(index) / 12 * 2 * .pi
            let r = 0.9 + 1.7 * p
            addTexel(&dust, IsoProjection.project(center.x + cos(a) * r, center.y + sin(a) * r, 0.15 + 0.4 * p), 3)
        }
        fill(&context, dust, 0xB9A487, Double(1 - p) * 0.6)
        fill(&context, warm, 0xFFD27A, Double(1 - p))
        fill(&context, violet, 0xC59BFF, Double(1 - p))
    }

    /// A falling meteor's tapering texel trail from `head` back to `tail`.
    static func drawMeteorTrail(context: inout GraphicsContext, head: CGPoint, tail: CGPoint) {
        let dx = tail.x - head.x, dy = tail.y - head.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let steps = Int(length / texel)
        var hot = Path(), warm = Path(), ember = Path()
        for index in 0..<steps {
            let u = CGFloat(index) / CGFloat(steps)
            let point = CGPoint(x: head.x + dx * u, y: head.y + dy * u)
            let size: CGFloat = u < 0.18 ? 3 : u < 0.5 ? 2 : 1
            if u > 0.6, index % 2 == 1 { continue }
            if u < 0.2 { addTexel(&hot, point, size) } else if u < 0.55 { addTexel(&warm, point, size) } else { addTexel(&ember, point, size) }
        }
        fill(&context, ember, 0xD0503A, 0.75)
        fill(&context, warm, 0xFF9F4A, 0.95)
        fill(&context, hot, 0xFFF1C2, 1)
    }

    /// An undertow drawn as staggered, open strokes in the water. No disc,
    /// colored aura or closed contour: the troughs and shredded foam carry it.
    static func drawWhirlpool(context: inout GraphicsContext, center: CGPoint, z: CGFloat, radius: CGFloat,
                              time: Double, strength: Double) {
        guard strength > 0.02, radius > 0.2 else { return }
        let phase = CGFloat((time * 0.4).truncatingRemainder(dividingBy: 2 * .pi))
        var shadows = Path(), eddies = Path(), foam = Path()
        for arm in 0..<3 {
            let head = 2 * CGFloat.pi * CGFloat(arm) / 3 - phase
            func p(_ u: CGFloat, depth: CGFloat) -> CGPoint {
                let r = radius * (0.78 + 1.17 * u) - depth
                let theta = head + u * (2.42 + CGFloat(arm) * 0.25)
                return IsoProjection.project(center.x + cos(theta) * r, center.y + sin(theta) * r, z)
            }
            for wave in 0..<5 {
                let u = CGFloat(wave) * 0.18 + CGFloat(arm) * 0.035
                let run: CGFloat = wave % 2 == 0 ? 0.13 : 0.095
                CityPixelGrid.effect.addQuadratic(&shadows, from: p(u, depth: 0.15),
                                                  control: p(u + run * 0.54, depth: 0.07),
                                                  to: p(u + run, depth: 0.15), cells: 2)
                if wave % 3 != 1 {
                    CityPixelGrid.effect.addQuadratic(&eddies, from: p(u + 0.01, depth: 0),
                                                      control: p(u + run * 0.6, depth: -0.04), to: p(u + run, depth: 0))
                }
                if (wave + arm) % 3 == 1 {
                    CityPixelGrid.detail.addLine(&foam, from: p(u + 0.04, depth: -0.045), to: p(u + 0.091, depth: -0.045))
                }
            }
        }
        fill(&context, shadows, 0x071716, 0.68 * strength)
        fill(&context, eddies, 0x9FB5B0, 0.62 * strength)
        fill(&context, foam, 0xD9E2DE, 0.78 * strength)
    }

    /// A clean pixel shooting star in screen space (backdrop).
    static func drawShootingStar(context: inout GraphicsContext, star: CityFantasyFrame.ShootingStar,
                                 size: CGSize, pixel: CGFloat, alpha: Double) {
        let p = CGFloat(star.progress)
        let start = CGPoint(x: star.start.x * size.width, y: star.start.y * size.height)
        let end = CGPoint(x: star.end.x * size.width, y: star.end.y * size.height)
        let head = CGPoint(x: start.x + (end.x - start.x) * p, y: start.y + (end.y - start.y) * p)
        let trail = min(p, 0.55)
        let tail = CGPoint(x: head.x - (end.x - start.x) * trail, y: head.y - (end.y - start.y) * trail)
        let fade = Double(min(1, (1 - p) * 4)) * alpha
        let dx = head.x - tail.x, dy = head.y - tail.y
        let steps = max(1, Int(hypot(dx, dy) / pixel))
        var bright = Path(), dim = Path()
        for index in 0...steps {
            let u = CGFloat(index) / CGFloat(steps)
            let x = ((tail.x + dx * u) / pixel).rounded() * pixel, y = ((tail.y + dy * u) / pixel).rounded() * pixel
            let rect = CGRect(x: x, y: y, width: pixel, height: pixel)
            if u > 0.7 { bright.addRect(rect) } else if index % (u > 0.35 ? 1 : 2) == 0 { dim.addRect(rect) }
        }
        let hx = (head.x / pixel).rounded() * pixel, hy = (head.y / pixel).rounded() * pixel
        bright.addRect(CGRect(x: hx - pixel, y: hy, width: 3 * pixel, height: pixel))
        bright.addRect(CGRect(x: hx, y: hy - pixel, width: pixel, height: 3 * pixel))
        context.fill(dim, with: .color(color(0xA9C8FF).opacity(fade * 0.55)))
        context.fill(bright, with: .color(color(0xFFFCEB).opacity(fade)))
    }
}

extension CityRenderer {
    func gatherFantasyLights(into field: CityVoxelFrame, frame f: CityFantasyFrame, visible: CGRect) {
        func seen(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) -> Bool {
            visible.insetBy(dx: -30, dy: -30).contains(IsoProjection.project(x, y, z))
        }
        func at(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> SIMD3<Float> { SIMD3(Float(x), Float(y), Float(z)) }
        if let visit = f.alien, seen(visit.landing.center.x, visit.landing.center.y) {
            for scout in visit.scouts where scout.opacity > 0.3 {
                field.emit(at(scout.x, scout.y, scout.z + 0.55), 0x9CFFB8, 0.9, Float(0.45 * scout.opacity))
            }
        }
        if let meteor = f.meteor, seen(meteor.site.x, meteor.site.y) {
            let site = meteor.site
            if let fall = meteor.fall {
                let point = CityWorldDirector.meteorPosition(site: site, fall: fall)
                field.emit(at(point.x, point.y, point.z), 0xFFB15C, 5, 1.5, castsPool: false)
            }
        }
        if let cthulhu = f.cthulhu, seen(cthulhu.site.x, cthulhu.site.y, 4) {
            let s = cthulhu.site, surface = CityWaterline.surfaceZ
            let risen = cthulhu.stage == .risen
            let eyes = Float(risen ? CityVoxelEldritch.cthulhuHeight * 0.72 : 0.9)
            field.emit(SIMD3(Float(s.x + 0.9), Float(s.y + 0.9), Float(surface) + eyes), 0x9FFFE0,
                       Float(risen ? 4.5 : 2.4), Float(risen ? 1.4 : 0.9), castsPool: false)
        }
        if let king = f.yellowKing, seen(king.x, king.y) {
            // Fixed height (not the bob) so lit sprites near him stay cached.
            field.emit(at(king.x, king.y, 0.34 + CityVoxelEldritch.yellowKingHeight), 0xF3DC8A, 1.4,
                       Float(0.6 * king.intensity), castsPool: false)
        }
    }

    /// Even distances down the trail, with emission times that follow the accelerating head.
    private static let meteorSmokePuffs: [(along: CGFloat, emittedAt: TimeInterval)] = (0..<56).map { index in
        let arc = Double(index) / 56
        return (CGFloat(arc), pow(arc, 1 / CityWorldDirector.meteorAcceleration) * CityWorldDirector.meteorFallDuration)
    }


    func enqueueFantasy(
        queue: inout CityLiveQueue, context: inout GraphicsContext, caster: CityRenderer,
        frame state: CityFrameState, plan: CityRenderPlan, date: Date, sample: CityPalette.Sample,
        titanAnchor: CGPoint, titanWake: Double,
        titanWinking: Bool, titanVisible: Bool, creatureHistory: CityCreaturePresentation,
        hitSink: CitySceneHitSink?
    ) {
        let f = state.fantasy
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let visible = plan.visibleRect.insetBy(dx: -24, dy: -24)
        func seen(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) -> Bool {
            visible.contains(IsoProjection.project(x, y, z))
        }

        // Woodland clearing: any free GPU sustains the red caps; night
        // swaps butterflies for fireflies without lighting the ground.
        if let fairy = f.fairy, seen(fairy.center.x, fairy.center.y) {
            let c = fairy.center
            let lush = fairy.glow > 0
            let origin = IsoProjection.project(c.x, c.y)
            let key = CityVoxelFantasy.fairyKey(lush: lush)
            let build = { CityVoxelFantasy.fairyRing(lush: lush) }
            caster.drawVoxelShadow(context: &context, key: key, at: origin, build: build)
            queue.enqueue(CitySceneEntity(
                id: "fantasy-fairy", layer: .world, anchor: CityWorldAnchor(x: c.x, y: c.y, z: 0),
                sortKey: IsoProjection.sortKey(x: c.x, y: c.y),
                box: .around(x: c.x, y: c.y, radius: CityFantasySites.fairyHalf, z0: 0, z1: lush ? 0.66 : 0.30),
                hitTarget: .fantasy(.fairyRing), minimumHitRadius: 6
            )) { [self] ctx in
                drawVoxel(context: &ctx, key: key, at: origin, build: build)
                if !state.policy.wet {
                    CityFairyGroveFX.drawInsects(context: &ctx, center: c, glow: fairy.glow, night: sample.night, time: time)
                }
            }
        }

        // Meteor strike and crystal crater.
        if let meteor = f.meteor {
            let site = meteor.site
            let origin = IsoProjection.project(site.x, site.y, 0)
            let sortKey = IsoProjection.sortKey(x: site.x, y: site.y)
            if meteor.reentrySmoke > 0.03 {
                let first = CityWorldDirector.meteorPosition(site: site, fall: 0)
                let start = IsoProjection.project(first.x, first.y, first.z)
                let bounds = CGRect(x: min(start.x, origin.x), y: min(start.y, origin.y),
                                    width: abs(start.x - origin.x), height: abs(start.y - origin.y))
                    .insetBy(dx: -22, dy: -22)
                if plan.visibleRect.intersects(bounds) {
                    queue.enqueue(CitySceneEntity(
                        id: "fantasy-reentry-smoke", layer: .aerial,
                        anchor: CityWorldAnchor(x: first.x, y: first.y, z: first.z),
                        sortKey: IsoProjection.sortKey(x: first.x, y: first.y) - 0.01,
                        screenBounds: bounds
                    )) { [self] ctx in
                        var context = ctx
                        var coal = Path(), ash = Path()
                        let dx = site.x - first.x, dy = site.y - first.y
                        for (index, puff) in Self.meteorSmokePuffs.enumerated() {
                            let age = meteor.elapsed - puff.emittedAt
                            guard age > 0 else { break }
                            let u = puff.along
                            let spread = reduceMotion ? 0 : CGFloat(min(1, age / 7))
                            let sway = CGFloat(index % 5 - 2) * (0.09 + 0.19 * spread)
                            let point = IsoProjection.project(first.x + dx * u + sway + spread * 1.6,
                                                              first.y + dy * u, first.z * (1 - u) + spread * 1.2)
                            let size: CGFloat = (meteor.grand ? 46 : 40) + (index % 4 == 0 ? 10 : 0) + 24 * spread
                            CityFantasyFX.addBillow(&coal, point, size)
                            CityFantasyFX.addBillow(&ash, CGPoint(x: point.x + size * CityFantasyFX.texel * 0.30,
                                                                 y: point.y - size * CityFantasyFX.texel * 0.24),
                                                   (size * 0.68).rounded())
                        }
                        CityFantasyFX.fill(&context, coal, 0x483D49, 0.68 * meteor.reentrySmoke)
                        CityFantasyFX.fill(&context, ash, 0x8B7F82, 0.50 * meteor.reentrySmoke)
                    }
                }
            }
            if let fall = meteor.fall {
                let p = CityWorldDirector.meteorPosition(site: site, fall: fall)
                if seen(p.x, p.y, p.z) {
                    let tailWorld = CityWorldDirector.meteorPosition(site: site, fall: max(0, fall - (meteor.grand ? 0.3 : 0.22)))
                    let headPoint = IsoProjection.project(p.x, p.y, p.z)
                    queue.enqueue(CitySceneEntity(
                        id: "fantasy-meteor", layer: .aerial, anchor: CityWorldAnchor(x: p.x, y: p.y, z: p.z),
                        sortKey: IsoProjection.sortKey(x: p.x, y: p.y),
                        projectedVisualBounds: CGRect(x: headPoint.x - 10, y: headPoint.y - 10, width: 20, height: 20),
                        hitTarget: .fantasy(.meteor), minimumHitRadius: 8
                    )) { [self] ctx in
                        var context = ctx
                        let tail = IsoProjection.project(tailWorld.x, tailWorld.y, tailWorld.z)
                        CityFantasyFX.drawMeteorTrail(context: &context, head: headPoint, tail: tail)
                        drawVoxel(context: &context, key: CityVoxelFantasy.meteorKey, at: headPoint,
                                  angle: Int(time * 6) & 15, surfaceZ: p.z, scale: meteor.grand ? 2.25 : 1.5,
                                  build: CityVoxelFantasy.meteor)
                    }
                }
            }
            if meteor.crater > 0.01, seen(site.x, site.y) {
                let heat = min(3, Int((meteor.heat * 3).rounded()))
                let key = CityVoxelFantasy.craterKey(heat: heat)
                let bowl = { CityVoxelFantasy.crater(heat: heat) }
                var ground = context
                ground.opacity *= meteor.crater
                drawVoxel(context: &ground, key: CityVoxelFantasy.scorchKey, at: origin, nearbyLights: false,
                          build: CityVoxelFantasy.scorch)
                // Cooling changes pigments and emission, not shadow geometry.
                caster.drawVoxelShadow(context: &ground, key: CityVoxelFantasy.craterKey(heat: 0), at: origin) {
                    CityVoxelFantasy.crater(heat: 0)
                }
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-crater", layer: .world, anchor: CityWorldAnchor(x: site.x, y: site.y, z: 0),
                    sortKey: sortKey,
                    box: .around(x: site.x, y: site.y, radius: 2.2, z0: 0, z1: CityScale.world(30)),
                    hitTarget: .fantasy(.meteor), minimumHitRadius: 6
                )) { [self] ctx in
                    var context = ctx
                    context.opacity *= meteor.crater
                    drawVoxel(context: &context, key: key, at: origin, build: bowl)
                }
            }
            if meteor.steam > 0.03 {
                let plumeBounds = CityWorldBox.around(x: site.x + 0.7, y: site.y, radius: 1.6, z0: 0.4, z1: 7.8)
                if plan.visibleRect.intersects(plumeBounds.projectedBounds) {
                    let clock = reduceMotion ? 0 : meteor.elapsed
                    queue.enqueue(CitySceneEntity(
                        id: "fantasy-crater-steam", layer: .world,
                        anchor: CityWorldAnchor(x: site.x, y: site.y, z: 0.45),
                        sortKey: sortKey + 0.04, box: plumeBounds
                    )) { ctx in
                        var context = ctx
                        var cloud = Path(), steam = Path(), lit = Path()
                        for index in 0..<18 {
                            let u = CGFloat((clock * 0.27 + Double(index) / 18).truncatingRemainder(dividingBy: 1))
                            let drift = u * u
                            let wobble = sin(u * 11 - CGFloat(clock * 0.65)) * (0.07 + 0.42 * u)
                            let point = IsoProjection.project(site.x + 1.4 * drift + wobble, site.y + 0.38 * drift,
                                                              0.54 + 6.7 * u)
                            let size = (12 + 43 * u).rounded()
                            CityFantasyFX.addBillow(&cloud, point, size)
                            let offset = CityFantasyFX.texel * size
                            let edge = CGPoint(x: point.x - offset * 0.22, y: point.y - offset * 0.20)
                            CityFantasyFX.addBillow(&steam, edge, (size * 0.76).rounded())
                            if u < 0.52 {
                                CityFantasyFX.addBillow(&lit, edge, (size * 0.44).rounded())
                            }
                        }
                        CityFantasyFX.fill(&context, cloud, 0x7C738C, 0.58 * meteor.steam)
                        CityFantasyFX.fill(&context, steam, 0xC1BDCA, 0.66 * meteor.steam)
                        CityFantasyFX.fill(&context, lit, 0xE9DCEB, 0.54 * meteor.steam)
                    }
                }
            }
            if let impact = meteor.impact, seen(site.x, site.y) {
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-impact", layer: .aerial, anchor: CityWorldAnchor(x: site.x, y: site.y, z: 0),
                    sortKey: sortKey
                )) { ctx in
                    var context = ctx
                    CityFantasyFX.drawSparkBurst(context: &context, center: site, progress: impact)
                }
            }
        }

        // The beam presses three bands of blades flat. This cached surface
        // imprint stays on the meadow after the UFO and scouts are gone.
        if let crop = f.cropCircle, crop.opacity > 0.02, seen(crop.center.x, crop.center.y) {
            var turf = context
            turf.opacity *= crop.opacity
            drawVoxel(context: &turf, key: "fantasy.crop-circle", at: IsoProjection.project(crop.center.x, crop.center.y),
                      nearbyLights: false) {
                var s = CityVoxelStack(baseZ: 1)
                let cell = 3
                for x in stride(from: -54, to: 54, by: cell) {
                    for y in stride(from: -54, to: 54, by: cell) {
                        let cx = x + 1, cy = y + 1
                        let r2 = cx * cx + cy * cy
                        let dark: UInt32
                        switch r2 {
                        case (11 * 11)..<(19 * 19), (27 * 27)..<(36 * 36): dark = 0x646C42
                        case (43 * 43)..<(54 * 54): dark = 0x545F37
                        default: continue
                        }
                        s.box(x, y, 0, cell, cell, 1, dark, material: .foliage)
                        // Laid blades run around the band rather than radiating outward.
                        let grain = ((x / cell * 13) ^ (y / cell * 7)) & 7
                        let straw: UInt32 = grain < 3 ? 0xA69C69 : 0x7E8050
                        if abs(cx) > abs(cy) {
                            s.box(x + grain % cell, y, 0, 1, cell, 1, straw, material: .foliage)
                        } else {
                            s.box(x, y + grain % cell, 0, cell, 1, 1, straw, material: .foliage)
                        }
                    }
                }
                return s
            }
        }

        // Alien scout party under the hovering saucer.
        if let visit = f.alien {
            let c = visit.landing.center
            if visit.beam > 0.02, seen(c.x, c.y) {
                let altitude = max(1, visit.ufo.altitude + CityVoxelAerial.world(CityVoxelAerial.ufoKeel))
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-beam", layer: .world, anchor: CityWorldAnchor(x: c.x, y: c.y, z: 0),
                    sortKey: IsoProjection.sortKey(x: c.x, y: c.y) + 0.05,
                    box: .around(x: c.x, y: c.y, radius: 1.5, z0: 0, z1: altitude)
                )) { ctx in
                    var context = ctx
                    context.blendMode = .screen
                    var motes = Path()
                    for k in 0..<14 {
                        let u = CGFloat((time * 0.3 + Double(k) * 0.137).truncatingRemainder(dividingBy: 1))
                        let a = CGFloat(k) * 2.39
                        let r = (0.25 + 0.9 * CGFloat(k % 5) / 5) * (0.5 + 0.5 * (1 - u))
                        CityFantasyFX.addTexel(&motes, IsoProjection.project(c.x + cos(a) * r, c.y + sin(a) * r,
                                                                             altitude * u))
                    }
                    CityFantasyFX.fill(&context, motes, 0xD8FFFF, 0.9 * visit.beam)
                }
            }
            for (index, scout) in visit.scouts.enumerated() where scout.opacity > 0.02 && seen(scout.x, scout.y) {
                let beat = Int((scout.phase * 4).rounded(.down)) & 3
                let scanning = scout.emote != nil
                let key = CityVoxelFantasy.scoutKey(beat: beat, walking: scout.walking, scanning: scanning)
                let angle = CityVoxelStack.angleStep(heading: scout.heading)
                let build = { CityVoxelFantasy.scout(beat: beat, walking: scout.walking, scanning: scanning) }
                var shade = context
                shade.opacity *= scout.opacity
                caster.drawVoxelShadow(context: &shade, key: key, at: IsoProjection.project(scout.x, scout.y, 0),
                                       angle: angle, elevation: CityScale.texels(scout.z), build: build)
                let target = visit.landing.target
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-scout-\(index)", layer: .world,
                    anchor: CityWorldAnchor(x: scout.x, y: scout.y, z: scout.z),
                    sortKey: IsoProjection.sortKey(x: scout.x, y: scout.y),
                    box: .around(x: scout.x, y: scout.y, radius: 0.2, z0: scout.z,
                                 z1: scout.z + CityScale.world(CityWorldDirector.scoutTexels)),
                    hitTarget: .fantasy(.alien), minimumHitRadius: 6
                )) { [self] ctx in
                    var context = ctx
                    context.opacity *= scout.opacity
                    let foot = IsoProjection.project(scout.x, scout.y, scout.z)
                    drawVoxel(context: &context, key: key, at: foot, angle: angle, surfaceZ: scout.z, build: build)
                    if scanning, index == 0, !state.policy.wet {
                        // Scanner sweep: a pulsing dotted cyan line to the subject.
                        let from = IsoProjection.project(scout.x + cos(scout.heading) * 0.15,
                                                         scout.y + sin(scout.heading) * 0.15, 0.28)
                        let to = IsoProjection.project(target.x, target.y, 0.2)
                        let steps = max(2, Int(hypot(to.x - from.x, to.y - from.y) / (CityFantasyFX.texel * 2)))
                        var dots = Path()
                        let pulse = Int(time * 8)
                        for i in 0...steps where (i + pulse) % 3 != 0 {
                            let u = CGFloat(i) / CGFloat(steps)
                            CityFantasyFX.addTexel(&dots, CGPoint(x: from.x + (to.x - from.x) * u,
                                                                  y: from.y + (to.y - from.y) * u))
                        }
                        CityFantasyFX.fill(&context, dots, 0x7FF6FF, 0.9)
                    }
                    if scout.emote != nil {
                        drawEmoteBubble(key: "emote.question", context: &context, at: foot,
                                        aboveWorldHeight: CityScale.world(CityWorldDirector.scoutTexels),
                                        date: date, sample: sample, phaseSeed: Double(index))
                    }
                }
            }
        }

        let panicSources = state.directives.panicSources
        let panicElapsed = state.directives.panicElapsed
        enqueueEldritch(queue: &queue, context: &context, caster: caster, frame: f, viewport: plan.visibleRect,
                        seen: seen, hitSink: hitSink)
        if let panicElapsed {
            let range = CityScape.riverLagoonRange
            let lagoon = CityScape.riverPoint((range.lowerBound + range.upperBound) / 2, lateral: 0)
            let site = f.cthulhu?.site ?? CGPoint(x: lagoon.x, y: lagoon.y)
            enqueueAbyssGulls(queue: &queue, site: site, sources: panicSources, elapsed: panicElapsed, seen: seen)
        }

        enqueueGolemTerrace(queue: &queue, caster: caster, frame: f.golem,
                            visible: plan.visibleRect, date: date, titanAnchor: titanAnchor,
                            wake: titanWake, winking: titanWinking, titanVisible: titanVisible, history: creatureHistory,
                            birdsActive: state.policy.golemBirds, panicSources: panicSources, panicElapsed: panicElapsed)

        // The same animated silhouette rides the sky and the ground. The
        // shadow can cross the viewport well before the dragon comes into it.
        if let dragon = f.dragon, dragon.opacity > 0.02, let lighting = voxelFrame?.lighting {
            let wing = reduceMotion ? 1 : CityVoxelFantasy.dragonWing(phase: dragon.wing)
            let angle = CityVoxelStack.angleStep(heading: dragon.heading)
            let body = IsoProjection.project(dragon.x, dragon.y, dragon.z)
            let key = CityVoxelFantasy.dragonKey(wing: wing)
            let build = { CityVoxelFantasy.dragon(wing: wing) }
            let viewport = plan.visibleRect
            let shadow = CityDragonScene.shadowProjection(dragon, lighting: lighting)
            if viewport.intersects(CityDragonScene.bounds(at: shadow.anchor, angle: angle, rise: shadow.rise)) {
                var shade = context
                shade.opacity *= lighting.shadowOpacity * dragon.opacity
                caster.drawVoxelShadow(context: &shade, key: key, at: shadow.anchor, angle: angle,
                                       scale: CityVoxelFantasy.dragonScale, layer: .opaqueCast, build: build)
            }
            let bodyBounds = CityDragonScene.bounds(at: body, angle: angle)
            if viewport.intersects(bodyBounds.insetBy(dx: -80, dy: -80)) {
                let visibleSwifts = viewport.insetBy(dx: -14, dy: -14)
                queue.enqueue(CitySceneEntity(
                    id: "fantasy-dragon", layer: .aerial, anchor: CityWorldAnchor(x: dragon.x, y: dragon.y, z: dragon.z),
                    sortKey: IsoProjection.sortKey(x: dragon.x, y: dragon.y),
                    projectedVisualBounds: bodyBounds,
                    hitTarget: dragon.opacity > 0.3 ? .fantasy(.dragon) : nil, minimumHitRadius: 10
                )) { [self] ctx in
                    var context = ctx
                    context.opacity *= dragon.opacity
                    CityDragonScene.drawSunbeams(context: &context, at: body, lighting: lighting, daylight: sample.dayAmount)
                    CityDragonScene.drawMotes(context: &context, around: dragon, time: time)
                    for index in 0..<CityDragonScene.swiftCount {
                        let swift = CityDragonScene.swift(index, around: dragon, time: time)
                        guard visibleSwifts.contains(swift.point) else { continue }
                        drawVoxel(context: &context, key: CityVoxelFantasy.dragonSwiftKey(beat: swift.beat),
                                  at: swift.point, angle: swift.angle, surfaceZ: swift.altitude,
                                  scale: CityVoxelFantasy.dragonSwiftScale, nearbyLights: false) {
                            CityVoxelFantasy.dragonSwift(beat: swift.beat)
                        }
                    }
                    if bodyBounds.intersects(viewport) {
                        drawVoxel(context: &context, key: key, at: body, angle: angle, surfaceZ: dragon.z,
                                  scale: CityVoxelFantasy.dragonScale, nearbyLights: false, build: build)
                    }
                }
            }
        }
    }

    /// Cthulhu in the lagoon and the Yellow King over his omen. Both are
    /// cached voxel stacks; per frame only texel FX and blits run.
    private func enqueueEldritch(
        queue: inout CityLiveQueue, context: inout GraphicsContext, caster: CityRenderer,
        frame f: CityFantasyFrame, viewport: CGRect, seen: (CGFloat, CGFloat, CGFloat) -> Bool,
        hitSink: CitySceneHitSink?
    ) {
        if let cthulhu = f.cthulhu {
            enqueueAbyssMonoliths(cthulhu.monoliths, queue: &queue, context: &context, caster: caster,
                                  viewport: viewport, hitSink: hitSink)
        }
        if let cthulhu = f.cthulhu, seen(cthulhu.site.x, cthulhu.site.y, 0) || seen(cthulhu.site.x, cthulhu.site.y, 10) {
            let site = cthulhu.site
            let surface = CityWaterline.surfaceZ
            let risen = cthulhu.stage == .risen
            let scale = CityVoxelEldritch.cthulhuScale
            let facing = CityVoxelStack.angleStep(heading: .pi / 4)
            let beat = Int(cthulhu.clock * 0.8) & 3
            let origin = IsoProjection.project(site.x, site.y, surface)
            let pool = risen ? CityFantasyLayout.abyssRadius : CityVoxelEldritch.cthulhuRadius + 0.3
            var wash = context
            clipAbyssWater(&wash)
            CityFantasyFX.drawWhirlpool(context: &wash, center: site, z: surface, radius: pool,
                                        time: cthulhu.clock, strength: risen ? 1 : 0.75)
            let bodyKey = risen ? CityVoxelEldritch.cthulhuBodyKey(beat: beat) : CityVoxelEldritch.cthulhuStirringKey(beat: beat)
            let bodyBuild = { risen ? CityVoxelEldritch.cthulhuBody(beat: beat) : CityVoxelEldritch.cthulhuStirring(beat: beat) }
            caster.drawVoxelShadow(context: &wash, key: bodyKey, at: origin, angle: facing, scale: scale,
                                   build: bodyBuild)
            let height = risen ? CityVoxelEldritch.cthulhuHeight : 1.6
            let bodyBox = CityWorldBox.around(x: site.x, y: site.y, radius: risen ? 7.7 : CityVoxelEldritch.cthulhuRadius,
                                              z0: surface, z1: surface + height)
            let bodyHit = hitSink.map { _ in
                CitySceneEntity(id: "fantasy-cthulhu", anchor: .init(x: site.x, y: site.y, z: surface),
                                sortKey: bodyBox.centroidKey, box: bodyBox, hitTarget: .fantasy(.cthulhu))
            }
            queue.enqueue(.init(sortKey: bodyBox.centroidKey, box: bodyBox)) { [self] ctx in
                var context = ctx
                drawVoxel(context: &context, key: bodyKey, at: origin, angle: facing, surfaceZ: surface, scale: scale,
                          hitSink: hitSink, hit: bodyHit, build: bodyBuild)
                // Fragments of the bow wave peel off each shoulder.
                var foam = Path()
                let reach = IsoProjection.s * (risen ? 2.45 : 1.65)
                for k in 0..<7 {
                    let lane = (CGFloat(k) - 3) / 3
                    let x = origin.x + lane * reach
                    let y = origin.y + (1 - abs(lane)) * 2.4 + (risen ? 4.3 : 2.4)
                        + 0.55 * sin(CGFloat(cthulhu.clock) * 2.2 + CGFloat(k) * 1.7)
                    let length = CGFloat(2 + k % 3)
                    CityPixelGrid.effect.addLine(&foam, from: CGPoint(x: x - length, y: y),
                                                 to: CGPoint(x: x + length * 0.35, y: y - abs(lane)))
                }
                CityFantasyFX.fill(&context, foam, 0xD6E1DD, 0.72)
            }
            if risen {
                // Tentacles rise around the whirlpool, leaving the face clear.
                let offsets: [CGFloat] = [-2.55, -1.7, -0.95, 0.95, 1.7, 2.55]
                for (index, offset) in offsets.enumerated() {
                    let a = .pi / 4 + offset
                    let x = site.x + cos(a) * CityVoxelEldritch.tentacleRing
                    let y = site.y + sin(a) * CityVoxelEldritch.tentacleRing
                    let variant = index % 3
                    let tentacleBeat = (beat + index) & 3
                    let key = CityVoxelEldritch.cthulhuTentacleKey(variant: variant, beat: tentacleBeat)
                    let build = { CityVoxelEldritch.cthulhuTentacle(variant: variant, beat: tentacleBeat) }
                    let angle = CityVoxelStack.angleStep(heading: a)
                    let foot = IsoProjection.project(x, y, surface)
                    caster.drawVoxelShadow(context: &wash, key: key, at: foot, angle: angle, scale: scale, build: build)
                    drawAbyssLeeWash(context: &wash, at: foot, time: cthulhu.clock, phase: CGFloat(index))
                    let box = CityWorldBox.around(x: x, y: y, radius: 0.45, z0: surface, z1: surface + 5)
                    let hit = hitSink.map { _ in
                        CitySceneEntity(id: "fantasy-tentacle-\(index)", anchor: .init(x: x, y: y, z: surface),
                                        sortKey: box.centroidKey, box: box, hitTarget: .fantasy(.cthulhu))
                    }
                    queue.enqueue(.init(sortKey: box.centroidKey, box: box)) { [self] ctx in
                        var context = ctx
                        drawVoxel(context: &context, key: key, at: foot, angle: angle, surfaceZ: surface, scale: scale,
                                  hitSink: hitSink, hit: hit, build: build)
                    }
                }
            }
        }

        if let king = f.yellowKing {
            let height = CityVoxelEldritch.yellowKingHeight
            let signZ = king.z + CityVoxelEldritch.yellowSignLift + 0.16 * sin(king.clock * 0.9)
            let top = signZ + CityVoxelEldritch.yellowSignHeight
            guard seen(king.x, king.y, king.z) || seen(king.x, king.y, king.z + height * 0.5)
                    || seen(king.x, king.y, signZ) || seen(king.x, king.y, top) else { return }
            let scale = CityVoxelEldritch.yellowKingScale
            let beat = Int(king.clock * 1.6) & 3
            let key = CityVoxelEldritch.yellowKingKey(beat: beat)
            let build = { CityVoxelEldritch.yellowKing(beat: beat) }
            let angle = CityVoxelStack.angleStep(heading: .pi / 4)
            let body = IsoProjection.project(king.x, king.y, king.z)
            let sign = IsoProjection.project(king.x, king.y, signZ)
            let wind = voxelFrame?.mood.wind ?? 0
            caster.drawVoxelShadow(context: &context, key: key, at: IsoProjection.project(king.x, king.y, 0),
                                   angle: angle, scale: scale,
                                   elevation: Int((CGFloat(CityScale.texels(king.z)) / scale).rounded()), build: build)
            queue.enqueue(CitySceneEntity(
                id: "fantasy-yellow-king", layer: .world, anchor: CityWorldAnchor(x: king.x, y: king.y, z: king.z),
                sortKey: IsoProjection.sortKey(x: king.x, y: king.y),
                box: .around(x: king.x, y: king.y, radius: CityFantasyLayout.kingHalf, z0: king.z, z1: top),
                hitTarget: .fantasy(.yellowKing), minimumHitRadius: 8
            )) { [self] ctx in
                var context = ctx
                // Paired ash and paper streams peel off on the leeward side.
                // Keep them behind the cloth and don't paint a circle of light.
                var ash = Path(), parchment = Path()
                for k in 0..<13 {
                    let u = (king.clock * (0.22 + 0.12 * wind) + Double(k) / 13).truncatingRemainder(dividingBy: 1)
                    let isPaper = k.isMultiple(of: 3)
                    let drift = 0.32 + u * (1.6 + 1.25 * wind)
                    let flutter = (0.1 + 0.2 * u) * sin(king.clock * 2.6 + Double(k) * 2.4 - u * 4)
                    let rise = Double((k * 7) % 13) / 13
                    let z = king.z + height * (0.18 + 0.58 * rise) + (isPaper ? -1.65 : 0.54) * u
                    let point = IsoProjection.project(king.x + drift + flutter, king.y - drift + flutter, max(0.1, z))
                    if isPaper {
                        CityFantasyFX.addTexel(&parchment, point, 5)
                        CityFantasyFX.addTexel(&parchment, CGPoint(x: point.x - 2 * CityFantasyFX.texel,
                                                                  y: point.y + 3 * flutter * CityFantasyFX.texel), 3)
                    } else {
                        CityFantasyFX.addTexel(&ash, point, k.isMultiple(of: 2) ? 3 : 2)
                    }
                }
                CityFantasyFX.fill(&context, ash, 0x9C7B5B, 0.7 * king.intensity)
                CityFantasyFX.fill(&context, parchment, 0xE6C989, 0.86 * king.intensity)
                drawVoxel(context: &context, key: key, at: body, angle: angle,
                          surfaceZ: king.z, scale: scale, build: build)
                drawVoxel(context: &context, key: CityVoxelEldritch.yellowSignKey, at: sign, angle: angle,
                          surfaceZ: signZ, scale: scale, nearbyLights: false, build: CityVoxelEldritch.yellowSign)
            }
        }
    }
}

// MARK: - Presentation history and wildlife

/// Short-lived visual history only; cluster state, routes and triggers are
/// still owned by the simulation. Key by retained layout, not by pose or view
/// position, so panning cannot move a planted print or restart a stone rise.
@MainActor
final class CityCreaturePresentation {
    private static let layouts: NSCache<NSUUID, CityCreaturePresentation> = {
        let cache = NSCache<NSUUID, CityCreaturePresentation>()
        cache.countLimit = 8
        return cache
    }()

    static func forLayout(_ id: UUID) -> CityCreaturePresentation {
        let key = id as NSUUID
        if let history = layouts.object(forKey: key) { return history }
        let history = CityCreaturePresentation()
        layouts.setObject(history, forKey: key)
        return history
    }

    private var ward = Transition()
    private var bloom = Transition()
    private struct Transition {
        var wasActive: Bool?
        var startedAt: TimeInterval?

        mutating func progress(active: Bool, now: TimeInterval, still: Bool, duration: TimeInterval) -> Double {
            if active && wasActive == false { startedAt = now }
            if !active || still || (startedAt.map { now < $0 || now >= $0 + duration } ?? false) {
                startedAt = nil
            }
            wasActive = active
            guard active else { return 0 }
            // Initially-active scenes and static captures start fully dressed.
            return startedAt.map { (now - $0) / duration } ?? 1
        }
    }

    func golem(ward defending: Bool, healthy: Bool, now: TimeInterval, still: Bool) -> (rise: Double, bloom: Double) {
        let rise = ward.progress(active: defending, now: now, still: still, duration: 1.04)
        let flowers = bloom.progress(active: healthy, now: now, still: still, duration: 1.15)
        return (rise, flowers)
    }

    struct Print {
        let point: CGPoint
        let heading: CGFloat
        let at: TimeInterval
    }
    private struct Gait {
        let pose: CityWorldDirector.KaijuPose
        let at: TimeInterval
    }
    private var gait: Gait?
    private(set) var prints: [Print] = []
    static let trailDuration: TimeInterval = 5

    func updateKaiju(pose: CityWorldDirector.KaijuPose, now: TimeInterval, still: Bool) {
        if still || (gait.map { now < $0.at } ?? false) || (prints.last.map { now < $0.at } ?? false) {
            gait = nil
            prints.removeAll(keepingCapacity: true)
            if still { return }
        }
        while let oldest = prints.first, now - oldest.at >= Self.trailDuration { prints.removeFirst() }
        guard pose.stride > 0 else {
            gait = nil
            return
        }
        defer { gait = Gait(pose: pose, at: now) }
        // A full phase wraps at the near foot's landing; the other foot
        // lands at half phase. Don't invent prints across a skipped frame.
        guard let last = gait, now > last.at, now - last.at < 0.7,
              (last.pose.heading < 0) == (pose.heading < 0),
              hypot(pose.x - last.pose.x, pose.y - last.pose.y) < 2 else { return }
        let near = pose.step < last.pose.step
        let far = last.pose.step < 0.5 && pose.step >= 0.5
        guard near || far else { return }
        let advance = pose.step - last.pose.step + (near ? 1 : 0)
        let u = ((near ? 1 : 0.5) - last.pose.step) / advance
        let x = last.pose.x + u * (pose.x - last.pose.x)
        let y = last.pose.y + u * (pose.y - last.pose.y)
        let across = 15 * CityScale.kaijuScale / CityScale.groundTexelsPerWorldUnit * (near ? 1 : -1)
        let ahead = pose.stride
        let point = pose.heading < 0 ? CGPoint(x: x + across, y: y + ahead) : CGPoint(x: x + ahead, y: y + across)
        prints.append(Print(point: point, heading: pose.heading, at: last.at + Double(u) * (now - last.at)))
    }

    private var flushAt: TimeInterval?
    private var flushSource: CGPoint?
    private var flushingTrees: [Tree] = []

    func flushingTrees(near source: CGPoint, startedAt start: TimeInterval, woods: [Tree]) -> [Tree] {
        if let flushSource, hypot(flushSource.x - source.x, flushSource.y - source.y) < 3 { return flushingTrees }
        if let flushAt, abs(flushAt - start) < 0.01 { return flushingTrees }
        flushSource = source
        flushAt = start
        flushingTrees.removeAll(keepingCapacity: true)
        // Pick the nearest three distinct crowns within earshot. Do this
        // once per roar, not for every wingbeat and not only when on camera.
        for _ in 0..<3 {
            var choice: Tree?
            var closest: CGFloat = 58 * 58
            for tree in woods {
                let dx = tree.x - source.x, dy = tree.y - source.y
                let distance = dx * dx + dy * dy
                if distance < closest, !flushingTrees.contains(where: { hypot($0.x - tree.x, $0.y - tree.y) < 4 }) {
                    closest = distance
                    choice = tree
                }
            }
            guard let choice else { break }
            flushingTrees.append(choice)
        }
        return flushingTrees
    }
}

/// Shared by the flight's culling, hit bounds and sunlight projection. All
/// dimensions here are in the dragon stack's local coarse texels.
enum CityDragonScene {
    private static let sculptPitch =
        CGFloat(CityVoxelFantasy.skySculptDensity) * CityVoxelFantasy.dragonScale * CityFantasyFX.texel

    static func bounds(at anchor: CGPoint, angle: Int, rise: CGVector = CGVector(dx: 0, dy: -1)) -> CGRect {
        let axisX = CityVoxelStack.screenDirection(local: CGVector(dx: 1, dy: 0), angleStep: angle)
        let axisY = CityVoxelStack.screenDirection(local: CGVector(dx: 0, dy: 1), angleStep: angle)
        // Contract with the sculpt: nose at +34, tail at -52, sails at ±36,
        // horns at +39. Pad for the normalized ink fringe at either stride.
        let midX = anchor.x - 9 * axisX.dx * sculptPitch + 19.5 * rise.dx * sculptPitch
        let midY = anchor.y - 9 * axisX.dy * sculptPitch + 19.5 * rise.dy * sculptPitch
        let rx = (43 * abs(axisX.dx) + 36 * abs(axisY.dx) + 19.5 * abs(rise.dx)) * sculptPitch + 3
        let ry = (43 * abs(axisX.dy) + 36 * abs(axisY.dy) + 19.5 * abs(rise.dy)) * sculptPitch + 3
        return CGRect(x: midX - rx, y: midY - ry, width: 2 * rx, height: 2 * ry)
    }

    /// Same bucketed ray as the cached voxel cast. Move the stamp by the
    /// altitude term instead of rerasterizing each time the body heaves.
    static func shadowProjection(_ dragon: CityFantasyFrame.Dragon, lighting: CityLighting.Sample)
        -> (anchor: CGPoint, rise: CGVector) {
        let geometry = lighting.geometryKey
        let dx = CGFloat(geometry.shadowXQuarterUnits) / 40
        let dy = CGFloat(geometry.shadowYQuarterUnits) / 40
        return (IsoProjection.project(dragon.x + dx * dragon.z, dragon.y + dy * dragon.z),
                CGVector(dx: dx - dy, dy: (dx + dy) * IsoProjection.fy / IsoProjection.s))
    }

    static let swiftCount = 5

    static func swift(_ index: Int, around dragon: CityFantasyFrame.Dragon, time: TimeInterval)
        -> (point: CGPoint, angle: Int, beat: Int, altitude: CGFloat) {
        let clock = CGFloat(time)
        let omega = 0.64 + 0.055 * CGFloat(index % 3)
        let theta = clock * omega + CGFloat(index) * 2 * .pi / CGFloat(swiftCount)
        let c = cos(theta), s = sin(theta), forward = cos(dragon.heading), right = sin(dragon.heading)
        // Elongated orbit: birds pass underneath the wing on the inside
        // turn, then climb clear on the outside turn.
        let localX = -6.4 + 9.2 * c, localY = 14.8 * s
        let x = dragon.x + localX * forward - localY * right
        let y = dragon.y + localX * right + localY * forward
        let z = dragon.z - 3.5 + 1.2 * cos(theta + 0.7)
        let heading = dragon.heading + atan2(14.8 * c, 3.2 / omega - 9.2 * s)
        let beat = Int(((clock * 3.8 + CGFloat(index) * 0.57) * 4).rounded(.down)) & 3
        return (IsoProjection.project(x, y, z), CityVoxelStack.angleStep(heading: heading), beat, z)
    }

    static func drawSunbeams(context: inout GraphicsContext, at anchor: CGPoint,
                             lighting: CityLighting.Sample, daylight: Double) {
        let opacity = daylight * (0.11 + (1 - lighting.altitude) * 0.20)
        guard opacity > 0.025 else { return }
        let towardShade = CGFloat(-lighting.screenSide), down: CGFloat = 0.8
        let length = hypot(towardShade, down)
        let dx = towardShade / length, dy = down / length
        let gold = CityFantasyFX.color(0xFFDA94)
        let bands = [0.18, 0.48, 0.78, 1, 0.68, 0.35, 0.13].map { $0 * opacity }
        var beams = context
        beams.blendMode = .screen
        for (lane, reach, width) in [(-33.0, 68.0, 7.0), (-12.0, 54.0, 4.0), (25.0, 62.0, 9.0)] as [(CGFloat, CGFloat, CGFloat)] {
            let cx = anchor.x - dy * lane, cy = anchor.y + dx * lane
            let start = CGPoint(x: cx - dx * reach, y: cy - dy * reach)
            let end = CGPoint(x: cx + dx * reach, y: cy + dy * reach)
            let edge = CGVector(dx: -dy * width, dy: dx * width)
            CityPixelGrid.effect.fillShaft(&beams, from: start, to: end,
                                           near: CGVector(dx: edge.dx * 0.38, dy: edge.dy * 0.38),
                                           far: edge, color: gold, bands: bands)
        }
    }

    static func drawMotes(context: inout GraphicsContext, around dragon: CityFantasyFrame.Dragon, time: TimeInterval) {
        var dust = Path(), gleams = Path()
        let forward = cos(dragon.heading), right = sin(dragon.heading)
        for i in 0..<22 {
            let slot = time * 0.48 + Double(i) / 22
            let u = CGFloat(slot - floor(slot))
            let x = -1.6 - 11.4 * u
            let y = CGFloat(i % 2 == 0 ? 1 : -1) * (1.3 + 4.0 * u) + sin(CGFloat(i) * 2.4 + u * 5) * 1.7
            let z = dragon.z + 1.8 - 4.4 * u + 1.2 * cos(CGFloat(i) * 1.7 + u * 4)
            let point = IsoProjection.project(dragon.x + forward * x - right * y, dragon.y + right * x + forward * y, z)
            if i.isMultiple(of: 4), u < 0.68 {
                CityFantasyFX.addTexel(&gleams, point, 5)
            } else {
                CityFantasyFX.addTexel(&dust, point, 3)
            }
        }
        CityFantasyFX.fill(&context, dust, 0xF7BC62, 0.56)
        CityFantasyFX.fill(&context, gleams, 0xFFE5A2, 0.87)
    }
}

enum CityFairyGroveFX {
    static func insectActivity(glow: Double, night: Double) -> (butterflies: Double, fireflies: Double) {
        guard glow > 0 else { return (0, 0) }
        let t = max(0, min(1, (night - 0.30) / 0.40))
        let dusk = t * t * (3 - 2 * t)
        let activity = 0.52 + 0.48 * sqrt(glow)
        return (activity * (1 - dusk), activity * dusk)
    }

    static func drawInsects(context: inout GraphicsContext, center: CGPoint, glow: Double, night: Double, time: TimeInterval) {
        let activity = insectActivity(glow: glow, night: night)
        guard activity.butterflies > 0.02 || activity.fireflies > 0.02 else { return }
        let clock = CGFloat(time)
        if activity.butterflies > 0.02 {
            var amber = Path(), blue = Path(), body = Path()
            let b = CityFantasyFX.texel
            for i in 0..<5 {
                let seed = CGFloat(i)
                let a = seed * 2.4 + clock * (i.isMultiple(of: 2) ? 0.82 : -0.63)
                let r = 0.64 + 0.30 * sin(seed * 1.8 + clock * 1.1)
                let z = 0.62 + 0.32 * cos(clock * 1.7 + seed * 2.7)
                let p = IsoProjection.project(center.x + r * cos(a), center.y + r * sin(a), z)
                let width = (1.2 + 3.2 * abs(sin(clock * 16 + seed))) * b
                let left = CGPoint(x: p.x - width, y: p.y - b), right = CGPoint(x: p.x + width, y: p.y - b)
                if i.isMultiple(of: 2) {
                    CityFantasyFX.addTexel(&amber, left, 4)
                    CityFantasyFX.addTexel(&amber, right, 4)
                } else {
                    CityFantasyFX.addTexel(&blue, left, 4)
                    CityFantasyFX.addTexel(&blue, right, 4)
                }
                CityFantasyFX.addTexel(&body, p, 2)
            }
            CityFantasyFX.fill(&context, amber, 0xFFBF5C, activity.butterflies)
            CityFantasyFX.fill(&context, blue, 0x86DDEC, activity.butterflies)
            CityFantasyFX.fill(&context, body, 0x532F36, activity.butterflies)
        }
        if activity.fireflies > 0.02 {
            var dim = Path(), gleams = Path(), cores = Path()
            for i in 0..<10 {
                let seed = CGFloat(i)
                let a = seed * 2.4 + clock * 0.43
                let r = 0.66 + 0.40 * sin(clock * 0.73 + seed * 1.8)
                let z = 0.43 + 0.40 * (0.5 + 0.5 * sin(clock * 0.91 + seed))
                let p = IsoProjection.project(center.x + r * cos(a), center.y + r * sin(a), z)
                if sin(clock * 3.6 + seed * 2.3) > 0 {
                    CityFantasyFX.addTexel(&gleams, p, 7)
                    CityFantasyFX.addTexel(&cores, p, 4)
                } else {
                    CityFantasyFX.addTexel(&dim, p, 3)
                }
            }
            CityFantasyFX.fill(&context, gleams, 0xDDE982, 0.22 * activity.fireflies)
            CityFantasyFX.fill(&context, dim, 0xCFEA80, 0.58 * activity.fireflies)
            CityFantasyFX.fill(&context, cores, 0xF6FFA2, activity.fireflies)
        }
    }
}

/// Fixed river contours and seeded whitecap sites; only the current's short
/// strokes and the shore fog advance with time.
@MainActor
private struct CityAbyssWaterGeometry {
    struct Crest {
        let center: CGPoint
        let phase: CGFloat
        let length: CGFloat
        let lean: CGFloat
        let whitecap: Bool
    }

    let wet: Path
    let shelf: Path
    let channel: Path
    let trench: Path
    let bounds: CGRect

    init(recessed: Bool) {
        let z = recessed ? CityWaterline.surfaceZ : 0
        let stations = CityScape.riverStations
        let shore = recessed ? CityShoreline.bevelRun + 0.08 : 0.20
        func band(_ low: CGFloat, _ high: CGFloat, stepped: Bool = false) -> Path {
            func p(_ station: CityScape.RiverStation, _ ratio: CGFloat) -> CGPoint {
                let west = station.west + 0.20, east = station.east - shore
                return IsoProjection.project(station.x + west + (east - west) * ratio, station.y, z)
            }
            let points = stations.map { p($0, low) } + stations.reversed().map { p($0, high) }
            var path = Path()
            if stepped {
                CityPixelGrid.effect.addPolygon(&path, points)
            } else {
                path.addLines(points)
                path.closeSubpath()
            }
            return path
        }
        let shoreline = band(0, 1)
        shelf = shoreline
        channel = band(0.13, 0.85, stepped: recessed)
        trench = band(0.34, 0.74, stepped: recessed)
        bounds = shoreline.boundingRect
        var wet = shoreline
        wet.addPath(CityShoreline.islandLens(expand: recessed ? CityShoreline.islandSandStep + 0.36 : 0.30,
                                            z: recessed ? z / 2 : 0))
        self.wet = wet
    }

    static let recessed = CityAbyssWaterGeometry(recessed: true)
    static let flat = CityAbyssWaterGeometry(recessed: false)

    static let crests: [Crest] = {
        var crests: [Crest] = []
        crests.reserveCapacity(CityScape.riverStationCount * 3)
        for station in CityScape.riverStations.dropFirst().dropLast() {
            let count = CityScape.riverLagoonRange.contains(station.s) ? 10 : 2
            for index in 0..<count {
                let seed = UInt(bitPattern: cityStableByteHash("abyss-crest-\(Int(station.s * 600))-\(index)"))
                let s = station.s + CGFloat(seed % 13) * 0.001 - 0.006
                let half = CityScape.riverHalfWidth(s), east = half + CityScape.riverLagoonBulge(s)
                let u = 0.08 + CGFloat((seed >> 8) % 85) * 0.01
                let world = CityScape.riverPoint(s, lateral: -half + (half + east) * u)
                guard !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
                crests.append(Crest(center: IsoProjection.project(world.x, world.y),
                                    phase: CGFloat((seed >> 16) % 100) * 0.15,
                                    length: 2.6 + CGFloat((seed >> 24) % 10) * 0.44,
                                    lean: CGFloat(Int((seed >> 29) % 9) - 4) * 0.23, whitecap: (seed >> 5) % 3 == 0))
            }
        }
        return crests.sorted { $0.center.x < $1.center.x }
    }()

    static func visibleCrests(in rect: CGRect) -> ArraySlice<Crest> {
        func lowerBound(_ x: CGFloat) -> Int {
            var low = 0, high = crests.count
            while low < high {
                let middle = (low + high) / 2
                if crests[middle].center.x < x { low = middle + 1 } else { high = middle }
            }
            return low
        }
        return crests[lowerBound(rect.minX)..<lowerBound(rect.maxX)]
    }
}

private enum CityAbyssGulls {
    static let scale: CGFloat = 0.62
    static let flightTime = 7.5
    static let count = 7
    static let keys = (0..<4).map { "fantasy.rlyeh.gull.\($0)" }

    static func stack(beat: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-3, -1, 0, 6, 2, 2, 0xC6CDCB, material: .matte)
        stack.box(2, -1, 1, 2, 2, 2, 0xE5E7DF, material: .matte)
        stack.box(4, 0, 1, 2, 1, 1, 0xB3A482, material: .matte)
        stack.box(-5, -1, 0, 3, 2, 1, 0xABB6B6, material: .matte)
        let lift = [1, 3, 1, -2][beat]
        for side in [-1, 1] {
            for span in 0..<7 {
                let y = side == 1 ? span + 1 : -span - 2
                let z = lift * span / 5
                stack.box(1 - span / 2, y, z, span < 4 ? 3 : 2, 1, 1,
                          span > 4 ? 0x525F63 : 0xD0D9D6, material: .matte)
            }
        }
        return stack
    }
}

extension CityRenderer {
    func clipAbyssWater(_ context: inout GraphicsContext) {
        let geometry = CityAbyssWaterGeometry.recessed
        context.clip(to: geometry.wet, style: FillStyle(eoFill: true))
    }

    func drawAbyssWater(context: inout GraphicsContext, cthulhu: CityFantasyFrame.Cthulhu, time: TimeInterval,
                        sample: CityPalette.Sample, wind: Double, visible: CGRect) {
        let geometry = CityAbyssWaterGeometry.recessed
        guard visible.intersects(geometry.bounds.insetBy(dx: -12, dy: -12)) else { return }
        let risen = cthulhu.stage == .risen
        let power = risen ? 1.0 : 0.76
        var surface = context
        clipAbyssWater(&surface)
        // A silted shelf and submerged trench, not a color filter over land.
        surface.fill(geometry.shelf, with: .color(nightified(RGB(r: 49, g: 82, b: 77), sample: sample).opacity(0.91 * power)))
        surface.fill(geometry.channel, with: .color(nightified(RGB(r: 19, g: 44, b: 43), sample: sample).opacity(0.92 * power)))
        surface.fill(geometry.trench, with: .color(nightified(RGB(r: 9, g: 25, b: 24), sample: sample).opacity(0.88 * power)))

        let drop = CityWaterline.screenDrop
        let drift = CGFloat(time * (0.9 + 0.7 * wind))
        var breaking = Path(), ripple = Path(), trough = Path()
        for crest in CityAbyssWaterGeometry.visibleCrests(in: visible) {
            let p = CGPoint(x: crest.center.x, y: crest.center.y + drop)
            guard visible.contains(p) else { continue }
            let cycle = drift + crest.phase
            let roll = sin(cycle)
            let x = p.x + 1.1 * roll, y = p.y + 0.7 * cos(cycle)
            let l = crest.length * (0.87 + 0.13 * roll)
            let dy = crest.lean
            let grid = CityPixelGrid.detail
            grid.addQuadratic(&trough, from: CGPoint(x: x - l * 0.46, y: y + 1.04),
                              control: CGPoint(x: x, y: y + 0.75 + dy * 0.5),
                              to: CGPoint(x: x + l * 0.54, y: y + 1.04 + dy), cells: 2, chords: 2)
            let cap = (crest.whitecap || roll > 0.66) && roll > (risen ? -0.35 : 0.22)
            if cap {
                grid.addQuadratic(&breaking, from: CGPoint(x: x - l * 0.5, y: y),
                                  control: CGPoint(x: x - l * 0.21, y: y - 0.55),
                                  to: CGPoint(x: x + l * 0.12, y: y + dy * 0.6), chords: 2)
                grid.addLine(&breaking, from: CGPoint(x: x + l * 0.28, y: y + dy * 0.64),
                             to: CGPoint(x: x + l * 0.5, y: y + dy))
            } else {
                grid.addQuadratic(&ripple, from: CGPoint(x: x - l * 0.43, y: y),
                                  control: CGPoint(x: x - l * 0.01, y: y - 0.38 + dy * 0.5),
                                  to: CGPoint(x: x + l * 0.36, y: y + dy), chords: 2)
            }
        }
        CityFantasyFX.fill(&surface, trough, 0x051614, 0.56 * power)
        CityFantasyFX.fill(&surface, ripple, 0x91A6A3, 0.36 * power)
        CityFantasyFX.fill(&surface, breaking, 0xD9E3DE, 0.73 * power)
    }

    private func enqueueAbyssMonoliths(_ rocks: [CityAbyssMonolith], queue: inout CityLiveQueue,
                                       context: inout GraphicsContext, caster: CityRenderer, viewport: CGRect,
                                       hitSink: CitySceneHitSink?) {
        let bodyCull = viewport.insetBy(dx: -24, dy: -24)
        var shadowSurface = context
        var clipped = false
        let z = CityWaterline.surfaceZ
        for (index, rock) in rocks.enumerated() {
            let c = rock.center
            let rect = rock.footprint
            let box = CityWorldBox(x: rect.minX, y: rect.minY, w: rect.width, d: rect.height, z0: z, z1: z + rock.height)
            guard bodyCull.intersects(box.projectedBounds) else { continue }
            let origin = IsoProjection.project(c.x, c.y, z)
            let shape = CityAbyssBasalt.shapes[rock.variant]
            if !clipped {
                clipAbyssWater(&shadowSurface)
                clipped = true
            }
            caster.drawVoxelShadow(context: &shadowSurface, key: rock.stackKey, at: origin,
                                   scale: CityAbyssBasalt.scale, build: shape.stack)
            let hit = hitSink.map { _ in
                CitySceneEntity(id: "abyss-monolith-\(index)", anchor: .init(x: c.x, y: c.y, z: z),
                                sortKey: box.centroidKey, box: box, hitTarget: .abyssMonolith)
            }
            queue.enqueue(.init(sortKey: box.centroidKey, box: box)) { [self] ctx in
                var context = ctx
                drawVoxel(context: &context, key: rock.stackKey, at: origin, surfaceZ: z, scale: CityAbyssBasalt.scale,
                          nearbyLights: false, hitSink: hitSink, hit: hit, build: shape.stack)
            }
        }
    }

    /// The lagoon colony takes flight away from the same disturbances as the
    /// inland flocks. The undisturbed shore has no circling gull overlay.
    func enqueueAbyssGulls(queue: inout CityLiveQueue, site: CGPoint, sources: [CGPoint], elapsed: TimeInterval,
                           seen: (CGFloat, CGFloat, CGFloat) -> Bool) {
        guard !reduceMotion, elapsed >= 0, elapsed < CityAbyssGulls.flightTime,
              let panic = Self.wildlifePanic(at: site, sources: sources, radius: 95) else { return }
        let origin = CityFantasyLayout.riverCoordinates(site).s
        for index in 0..<CityAbyssGulls.count {
            let age = elapsed - Double(index) * 0.115
            guard age > 0 else { continue }
            let s = origin + CGFloat(index - 3) * 0.009
            let shore = CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)
            let start = CityScape.riverPoint(s, lateral: shore + 0.15 * CGFloat(index % 3))
            let heading = panic.heading + CGFloat(index - 3) * 0.2
            let speed = (1.65 + 0.22 * CGFloat(index % 3)) * (0.65 + 0.55 * panic.strength)
            let vx = cos(heading) * speed, vy = sin(heading) * speed
            let x = start.x + vx * CGFloat(age), y = start.y + vy * CGFloat(age)
            let z = CGFloat(0.25 + 6.5 * (1 - exp(-age * 0.64)) + age * 0.55)
            guard seen(x, y, z) else { continue }
            let point = IsoProjection.project(x, y, z)
            let beat = Int(age * 8 + Double(index)) & 3
            let angle = CityVoxelStack.angleStep(heading: heading)
            let opacity = min(1, age * 4, (CityAbyssGulls.flightTime - elapsed) * 0.8)
            queue.enqueue(CitySceneEntity(
                id: "abyss-gull-\(index)", layer: .aerial, anchor: CityWorldAnchor(x: x, y: y, z: z),
                sortKey: IsoProjection.sortKey(x: x, y: y),
                projectedVisualBounds: CGRect(x: point.x - 5, y: point.y - 4, width: 10, height: 8)
            )) { [self] ctx in
                var bird = ctx
                bird.opacity *= opacity
                drawVoxel(context: &bird, key: CityAbyssGulls.keys[beat], at: point, angle: angle, surfaceZ: z,
                          scale: CityAbyssGulls.scale, nearbyLights: false) { CityAbyssGulls.stack(beat: beat) }
            }
        }
    }

    /// A short wake on the lee side of a rising tentacle, never a ring.
    func drawAbyssLeeWash(context: inout GraphicsContext, at foot: CGPoint, time: Double, phase: CGFloat) {
        let shift = 0.65 * sin(CGFloat(time) * 1.7 + phase)
        var foam = Path()
        CityPixelGrid.detail.addLine(&foam, from: CGPoint(x: foot.x + shift - 2.3, y: foot.y + 1.8),
                                     to: CGPoint(x: foot.x + shift + 0.9, y: foot.y + 1.3))
        CityPixelGrid.detail.addLine(&foam, from: CGPoint(x: foot.x + shift + 2.0, y: foot.y + 1.2),
                                     to: CGPoint(x: foot.x + shift + 3.3, y: foot.y + 0.9))
        CityFantasyFX.fill(&context, foam, 0xD1DBD6, 0.69)
    }

    func drawAbyssShoreFog(context: inout GraphicsContext, cthulhu: CityFantasyFrame.Cthulhu, time: TimeInterval,
                          wind: Double, visible: CGRect) {
        let originS = CityFantasyLayout.riverCoordinates(cthulhu.site).s
        let power = cthulhu.stage == .risen ? 1.0 : 0.62
        let mist = Color(red: 0.72, green: 0.80, blue: 0.78)
        let visible = visible.insetBy(dx: -46, dy: -16)
        for index in 0..<10 {
            let phase = CGFloat(time * 0.34 + Double(index) * 1.22)
            let side: CGFloat = index.isMultiple(of: 3) ? -1 : 1
            let s = originS + CGFloat(index - 4) * 0.024 + sin(phase) * 0.012
            guard (0.04...0.96).contains(s) else { continue }
            func bankPoint(_ s: CGFloat) -> CGPoint {
                let bulge = side > 0 ? CityScape.riverLagoonBulge(s) : 0
                let offset = side * (CityScape.riverHalfWidth(s) + bulge - 0.6 + cos(phase) * CGFloat(0.7 + wind))
                let p = CityScape.riverPoint(s, lateral: offset)
                return IsoProjection.project(p.x, p.y, 0.22 + sin(phase) * 0.12)
            }
            let c = bankPoint(s)
            guard visible.contains(c) else { continue }
            let a = bankPoint(s - 0.025), b = bankPoint(s + 0.025)
            let dx = b.x - a.x, dy = b.y - a.y
            let length = max(1, hypot(dx, dy))
            let ux = dx / length, uy = dy / length
            let run = 16 + CGFloat(index % 4) * 5 + 2 * sin(phase)
            let loft = 3.4 + CGFloat(index % 3) * 1.1 + 0.8 * cos(phase)
            func p(_ along: CGFloat, _ cross: CGFloat) -> CGPoint {
                CGPoint(x: c.x + ux * along - uy * cross, y: c.y + uy * along + ux * cross)
            }
            let alpha = power * (0.44 + 0.08 * Double(cos(phase)))
            var fringe = Path(), wisps = Path()
            for knot in -6...6 {
                let u = CGFloat(knot) / 7
                let q = p(u * run, 1.7 * sin(phase + u * 6))
                let span = loft * (1 - 0.7 * abs(u))
                CityFantasyFX.addBillow(&fringe, q, span * 1.8 / CityFantasyFX.texel)
                let glint = p(u * run + 2, 0.7 * sin(phase + u * 6))
                CityFantasyFX.addBillow(&wisps, glint, span * 0.94 / CityFantasyFX.texel)
            }
            context.fill(fringe, with: .color(mist.opacity(alpha * 0.47)))
            context.fill(wisps, with: .color(mist.opacity(alpha * 0.54)))
        }
    }
}

// MARK: - Roof events

extension CityRenderer {
    /// Recessed iron heat exchanger. Two banks of incandescent fins and a
    /// lipped outlet fit on the roof peak, independently of pavilion style.
    nonisolated static func coolingStack() -> CityVoxelStack {
        var stack = CityVoxelStack()
        stack.box(-21, -16, -6, 42, 32, 7, 0x353443, material: .metal)
        stack.box(-18, -13, 1, 36, 26, 20, 0x423942, material: .metal)
        for z in stride(from: 3, through: 15, by: 4) {
            for x in [-15, 1] {
                stack.box(x, 13, z, 14, 2, 2, 0xFF892E, material: .metal, emission: 245)
            }
            stack.box(18, -10, z, 2, 20, 2, 0xFFB14D, material: .metal, emission: 242)
        }
        stack.box(-20, -15, 20, 40, 30, 3, 0x877677, material: .metal)
        stack.box(-16, -11, 23, 32, 22, 1, 0x302838, material: .metal)
        for x in stride(from: -14, through: 14, by: 5) {
            stack.box(x, -11, 24, 2, 22, 1, 0xAD8C73, material: .metal)
        }
        return stack
    }

    func drawRoofEvent(_ context: inout GraphicsContext, anchor: CityWorldAnchor, failure: CityBlockPower.Failure?,
                       sample: CityPalette.Sample, time: Double, wind: Double) {
        var point = IsoProjection.project(anchor.x, anchor.y, anchor.z)
        if let failure {
            // A local service marker remains legible under Reduce Motion.
            // Only the brief discharge animates; no smoke or power loss.
            var marker = context
            marker.opacity *= failure.strength
            drawVoxel(context: &marker, key: "roof.service.\(failure.arc)", at: point,
                      surfaceZ: anchor.z, nearbyLights: false) { CityVoxelRuins.serviceBeacon(arc: failure.arc) }
            return
        }
        drawVoxel(context: &context, key: "roof.cooler", at: point, surfaceZ: anchor.z, nearbyLights: false,
                  build: Self.coolingStack)
        point.y -= 25 * CityFantasyFX.texel
        let rise: CGFloat = 14
        let seed = Double(anchor.x * 0.67 + anchor.y * 0.31)
        let phase = reduceMotion ? 0.06 : time * 0.31 + seed
        for i in 0..<9 {
            let cycle = phase + Double(i) / 9
            let u = cycle - floor(cycle)
            let x = point.x + (1 + 4 * wind) * u * u + sin(seed + u * 8) * (0.35 + u)
            let y = point.y - rise * u
            var cloud = Path()
            CityFantasyFX.addBillow(&cloud, CGPoint(x: x, y: y), 8 + 16 * u)
            let color: UInt32 = i % 2 == 0 ? 0xE4EFF1 : 0xFFF6DD
            CityFantasyFX.fill(&context, cloud, color, 0.68 * (1 - u))
        }
    }
}

extension CityRenderer {
    struct LifeScale {
        let smokeRadius: CGFloat
        let fireworkRadius: CGFloat
    }

    static func lifeScale(in band: ZoomBand) -> LifeScale {
        band == .province
            ? LifeScale(smokeRadius: 0.6, fireworkRadius: 0.7)
            : LifeScale(smokeRadius: 1, fireworkRadius: 1)
    }

    static func dynamicActorOpacity(lod: CityDetailLevel) -> Double {
        let range = CityDetailLevel.actors
        let bottomRampUpperBound = range.lowerBound + (range.upperBound - range.lowerBound) * 0.2
        return lod.fade(range.lowerBound...bottomRampUpperBound)
    }

    static func pedestrianHeading(
        routeMetrics: CityWorldDirector.RouteMetrics,
        progress: CGFloat,
        isReturning: Bool
    ) -> CGSize {
        guard let segment = routeMetrics.segmentEndpoints(progress: progress) else { return CGSize(width: 1, height: 0) }
        let projectedStart = IsoProjection.project(segment.start.x, segment.start.y)
        let projectedEnd = IsoProjection.project(segment.end.x, segment.end.y)
        let direction: CGFloat = isReturning ? -1 : 1
        return CGSize(
            width: (projectedEnd.x - projectedStart.x) * direction,
            height: (projectedEnd.y - projectedStart.y) * direction
        )
    }

    /// Drain and recovery rings spread across the ground from the plot:
    /// amber for a drain, emerald for a recovery.
    func drawDirectorGroundEvents(
        context: inout GraphicsContext,
        frame: CityFrameState,
        date: Date,
        sample: CityPalette.Sample
    ) {
        guard !frame.statusRingsByPlot.isEmpty else { return }
        let plotsByID = Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, $0) })
        for (plotID, ring) in frame.statusRingsByPlot.sorted(by: { $0.key < $1.key }) {
            guard let plot = plotsByID[plotID],
                  let progress = CityWorldSimulation.eventProgress(since: ring.start, duration: CityWorldSimulation.statusRingDuration, at: date)
            else { continue }
            let status: StatusRing = ring.drained ? .amber : .emerald
            let z = (plot.isCivic ? sitePose(for: plot).deckZ : CityScale.plotSlabHeight) + 0.02
            let waves = reduceMotion ? [0.55] : [progress, progress - 0.3].filter { $0 > 0 }
            for wave in waves {
                let grow = 1 + 6 * CGFloat(wave)
                let corners = [
                    IsoProjection.project(plot.x - grow, plot.y - grow, z),
                    IsoProjection.project(plot.x + plot.w + grow, plot.y - grow, z),
                    IsoProjection.project(plot.x + plot.w + grow, plot.y + plot.d + grow, z),
                    IsoProjection.project(plot.x - grow, plot.y + plot.d + grow, z),
                ]
                var path = Path()
                let fade = reduceMotion ? 0.6 : (1 - wave)
                CityPixelGrid.effect.addPolyline(&path, corners, closed: true, dash: 6, gap: 3)
                context.fill(path, with: .color(status.pigment.color.opacity(0.85 * fade)))
            }
        }
    }

    /// Job starts (pad dust + flare), clicked buildings (load pulse),
    /// shaken trees (leaf burst) and honking cars (headlight flash).
    func enqueueDirectorEvents(
        queue: inout CityLiveQueue,
        frame: CityFrameState,
        date: Date,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
        let plotsByID = frame.arrivalsByPlot.isEmpty && frame.plotPulseByPlot.isEmpty
            ? [:] : Dictionary(uniqueKeysWithValues: scape.plots.map { ($0.id, $0) })
        for (plotID, start) in frame.arrivalsByPlot.sorted(by: { $0.key < $1.key }) {
            guard let plot = plotsByID[plotID], !plot.isCivic,
                  let progress = CityWorldSimulation.eventProgress(since: start, duration: CityWorldSimulation.arrivalDuration, at: date)
            else { continue }
            let p = reduceMotion ? 0.35 : progress
            let fx = plot.x + plot.w * 0.5, fy = plot.y + plot.d
            queue.enqueue(
                CitySceneEntity(
                    id: "arrival-\(plotID)",
                    layer: .world,
                    anchor: CityWorldAnchor(x: fx, y: fy, z: CityScale.plotSlabHeight),
                    sortKey: IsoProjection.sortKey(x: fx, y: fy),
                    box: CityWorldBox(x: plot.x, y: fy, w: plot.w, d: 0.8, z0: 0, z1: 1.6)
                )
            ) { ctx in
                // Dust kicked up along the pad's front edge, plus the
                // entrance flare climbing the door.
                for i in 0..<3 where !frame.policy.wet {
                    let along = (CGFloat(i) + 0.5) / 3
                    CityWeatherFX.drawArrivalDust(
                        context: &ctx,
                        at: IsoProjection.project(plot.x + plot.w * along, fy + 0.3, CityScale.plotSlabHeight),
                        progress: p
                    )
                }
                CityWeatherFX.drawEntranceFlare(
                    context: &ctx,
                    at: IsoProjection.project(fx, fy + 0.2, CityScale.plotSlabHeight),
                    progress: p
                )
            }
        }
        for (plotID, start) in frame.plotPulseByPlot.sorted(by: { $0.key < $1.key }) {
            guard let plot = plotsByID[plotID],
                  let progress = CityWorldSimulation.eventProgress(since: start, duration: CityWorldSimulation.plotPulseDuration, at: date)
            else { continue }
            let p = reduceMotion ? 0.3 : progress
            let load = plot.isCivic
                ? Double(plot.cpuBucket ?? 0) / 4
                : Double(plot.node.allocatedGPUCount) / Double(max(1, plot.node.totalGPUCount))
            let height = (plot.isCivic ? sitePose(for: plot).deckZ : CityScale.plotSlabHeight) + CGFloat(p) * (3 + 16 * CGFloat(load))
            queue.enqueue(
                CitySceneEntity(
                    id: "pulse-\(plotID)",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: plot.x, y: plot.y, z: height),
                    sortKey: IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d)
                )
            ) { ctx in
                // A ring climbs the tower to the node's current load.
                CityWeatherFX.drawLoadPulse(
                    context: &ctx,
                    footprintCorners: [
                        IsoProjection.project(plot.x, plot.y, height),
                        IsoProjection.project(plot.x + plot.w, plot.y, height),
                        IsoProjection.project(plot.x + plot.w, plot.y + plot.d, height),
                        IsoProjection.project(plot.x, plot.y + plot.d, height),
                    ],
                    progress: p
                )
            }
        }
        for (index, burst) in frame.leafBursts.enumerated() {
            guard let progress = CityWorldSimulation.eventProgress(since: burst.start, duration: CityWorldSimulation.leafBurstDuration, at: date) else { continue }
            let p = reduceMotion ? 0.4 : progress
            queue.enqueue(
                CitySceneEntity(
                    id: "leaves-\(index)",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: burst.x, y: burst.y, z: burst.z),
                    sortKey: IsoProjection.sortKey(x: burst.x, y: burst.y)
                )
            ) { ctx in
                CityWeatherFX.drawLeafBurst(
                    context: &ctx,
                    at: IsoProjection.project(burst.x, burst.y, burst.z),
                    progress: p,
                    bloomingCherry: burst.bloomingCherry
                )
            }
        }
    }

    func enqueueHonk(
        queue: inout CityLiveQueue, id: String, x: CGFloat, y: CGFloat, alongX: Bool, progress: Double, surfaceZ: CGFloat = 0
    ) {
        let p = reduceMotion ? 0.3 : progress
        let heading = atan2(Double(IsoProjection.fy), Double(IsoProjection.s))
        queue.enqueue(CitySceneEntity(
            id: "honk-\(id)", layer: .aerial,
            anchor: CityWorldAnchor(x: x, y: y, z: surfaceZ + 0.6),
            sortKey: IsoProjection.sortKey(x: x, y: y)
        )) { ctx in
            CityWeatherFX.drawHeadlightFlash(
                context: &ctx,
                at: IsoProjection.project(x + (alongX ? 0.9 : 0.2), y + (alongX ? 0.2 : 0.9), surfaceZ + 0.4),
                headingRadians: alongX ? heading : .pi - heading,
                progress: p
            )
            CityWeatherFX.drawHornSpark(context: &ctx, at: IsoProjection.project(x, y, surfaceZ + 1.2), progress: p)
        }
    }

    // MARK: Cluster mood

    /// Storm wash over the terrain. The ground plate bakes it (clipped to the
    /// ground, under the chasm sky); podiums and other live ground decals use
    /// the same ink and strength so the two passes match exactly.
    nonisolated static let stormWashInk = RGB(r: 14, g: 29.3, b: 57.4)

    nonisolated static func stormWashOpacity(night: Double) -> Double { 0.48 - 0.25 * night }

    nonisolated static func stormWash(night: Double) -> Color {
        stormWashInk.color.opacity(stormWashOpacity(night: night))
    }

    /// Ground decals of the weather: cloud shadows always drift; surge and
    /// storm add slate puddles and rain ripples on surviving asphalt.
    func drawMoodGround(
        context: inout GraphicsContext,
        mood: ClusterMood,
        policy: CityWorldPolicy,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        time: TimeInterval
    ) {
        let shadows = CityWeatherFX.cloudShadows(
            time: time,
            tier: mood.tier,
            wind: mood.wind,
            worldBounds: staticPaths.groundWorldBounds
        )
        CityWeatherFX.drawCloudShadows(shadows, in: &context, sample: sample, tier: mood.tier)
        guard policy.wet else { return }
        let index = roadCondition?.puddleIndex ?? staticPaths.puddleIndex
        let visible = index.indices(intersecting: plan.viewport)
        guard !visible.isEmpty else { return }
        let anchors = roadCondition?.puddles ?? staticPaths.puddleAnchors
        let road = visible.map { anchors[$0] }
        let intensity = mood.tier == .storm ? 1.0 : 0.5
        var pavement = context
        pavement.clip(to: roadCondition?.asphalt ?? staticPaths.asphalt)
        CityWeatherFX.drawPuddles(roadCondition?.puddleInk ?? staticPaths.puddleInk, visible: visible,
                                  in: &pavement, sample: sample, intensity: intensity)
        let ripples = CityWeatherFX.puddleRipples(time: time, anchors: road, intensity: intensity)
        CityWeatherFX.drawPuddleRipples(ripples, in: &pavement, sample: sample)
    }

    func telemetryQueueEmote(jobID: String?) -> String? {
        guard let jobID, let cue = telemetry?.queue[jobID] else { return nil }
        return switch cue.kind {
        case .dependency: "emote.dependency"
        case .reservation: "emote.reservation"
        case .blocked: cue.isQuota ? "emote.clock" : "emote.alarm"
        }
    }

    func enqueueTelemetry(queue: inout CityLiveQueue, plan: CityRenderPlan, frame: CityFrameState,
                          sample: CityPalette.Sample, band: ZoomBand, date: Date, hitSink: CitySceneHitSink? = nil) {
        let data = frame.directives.telemetry
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let lighting = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm)
        let caster = shadowPainter(lighting)
        var reservations: Set<String> = []
        if band != .province {
            for cue in data.queue.values where cue.kind == .reservation {
                reservations.formUnion(cue.targetPlotIDs)
            }
        }
        for plot in plan.visiblePlots {
            let block = data[plot.id]
            if block?.isStale == true {
                let phase = Double(Self.byteHash(plot.id) & 31) / 8
                enqueueStaleVeil(queue: &queue, plot: plot, time: time + phase, night: sample.night)
            }
            guard band != .province, ruinTier(for: plot)?.dark != true else { continue }
            let freeing = block?.freeingSoonSeconds != nil
            let reserved = reservations.contains(plot.id)
            guard freeing || reserved, let site = staticPaths.placement.telemetryFrontages[plot.id] else { continue }
            let floating = plot.isCivic
            let lift = floating ? sitePose(for: plot).lift : 0
            let groundCaster = plot.isCivic ? nil : caster
            let layer: CityLiveLayer = floating ? .aerial : .world
            let propAngle = CityVehicleHeading(direction: site.tangent).angle
            if reserved, let site = site.stanchions ?? (freeing ? nil : site.staging) {
                let anchor = CityWorldAnchor(x: site.x, y: site.y, z: site.z + lift)
                enqueueTelemetryProp(queue: &queue, view: plan.visibleRect, id: "\(plot.id)-reserved",
                                     key: "telemetry.reserved", anchor: anchor, radius: 0.43,
                                     height: CityScale.world(22), layer: layer, angle: propAngle,
                                     target: .telemetryProp(.reservationStanchions, plotID: plot.id),
                                     caster: groundCaster, receiver: plot.id, hitSink: hitSink, locator: .reservation,
                                     build: CityVoxelProps.reservationStanchions)
            }
            if freeing {
                enqueueTelemetryProp(queue: &queue, view: plan.visibleRect, id: "\(plot.id)-dispatch-crates",
                                     key: "telemetry.dispatch-crates",
                                     anchor: CityWorldAnchor(x: site.staging.x, y: site.staging.y, z: site.staging.z + lift),
                                     radius: 0.49, height: CityScale.world(34), layer: layer,
                                     target: .telemetryProp(.dispatchCrates, plotID: plot.id),
                                     caster: groundCaster, receiver: plot.id, hitSink: hitSink,
                                     build: CityVoxelProps.dispatchCrates)
            }
        }
        if !frame.policy.wet, !data.links.isEmpty {
            enqueueTelemetryLinks(queue: &queue, plan: plan, links: data.links, time: time,
                                  night: sample.night, hitSink: hitSink)
        }
    }

    private func enqueueTelemetryProp(queue: inout CityLiveQueue, view: CGRect, id: String,
                                      key: String, anchor: CityWorldAnchor, radius: CGFloat, height: CGFloat,
                                      layer: CityLiveLayer = .world,
                                      angle: Int = 0, target: CityHitTarget,
                                      caster: CityRenderer? = nil, receiver: String? = nil,
                                      hitSink: CitySceneHitSink?, locator: CityTelemetryLocator? = nil,
                                      build: @escaping () -> CityVoxelStack) {
        let box = CityWorldBox.around(x: anchor.x, y: anchor.y, radius: radius, z0: anchor.z, z1: anchor.z + height)
        let bounds = box.projectedBounds
        guard view.intersects(bounds) else { return }
        let point = IsoProjection.project(anchor.x, anchor.y, anchor.z)
        if let caster {
            queue.shadows.add(on: receiver) { ctx in
                caster.drawVoxel(context: &ctx, key: key, at: point, angle: angle, surfaceZ: anchor.z, build: build)
            }
        }
        let hit = hitSink.map { _ in
            CitySceneEntity(id: "telemetry-\(id)", layer: layer, anchor: anchor, sortKey: box.centroidKey,
                            box: box, screenBounds: bounds, hitTarget: target, minimumHitRadius: 4)
        }
        queue.enqueue(.init(layer: layer, sortKey: box.centroidKey, box: box, screenBounds: bounds)) { ctx in
            drawVoxel(context: &ctx, key: key, at: point, angle: angle, surfaceZ: anchor.z,
                      nearbyLights: caster != nil, hitSink: hitSink, hit: hit, locator: locator, build: build)
        }
    }

    private func enqueueTelemetryLinks(queue: inout CityLiveQueue, plan: CityRenderPlan,
                                       links: [CityTelemetryDirectives.Link], time: Double, night: Double,
                                       hitSink: CitySceneHitSink?) {
        // A roof may serve several links; resolve its live pose just once.
        var anchors: [String: CityWorldAnchor] = [:]
        func roof(_ id: String) -> CityWorldAnchor? {
            if let existing = anchors[id] { return existing }
            guard let plot = scape.plots.first(where: { $0.id == id }), ruinTier(for: plot)?.dark != true else { return nil }
            let anchor: CityWorldAnchor
            if plot.isCivic {
                let mass = plot.civicArchetype.silo
                let deckZ = sitePose(for: plot).deckZ
                anchor = CityWorldAnchor(x: plot.x + mass.footprint.midX, y: plot.y + mass.footprint.midY,
                                         z: deckZ + mass.roofH)
            } else {
                guard let tower = eraHost(for: plot) else { return nil }
                anchor = voxelFrame != nil ? CityVoxelBuildings.roofAnchor(plot: plot, building: tower)
                    : CityWorldAnchor(x: plot.x + tower.ox + tower.bw / 2, y: plot.y + tower.oy + tower.bd / 2,
                                      z: CityScale.plotSlabHeight + min(tower.h, Self.maxBuildingWorldHeight) + 0.6)
            }
            anchors[id] = anchor
            return anchor
        }
        for link in links {
            guard let from = roof(link.sourcePlotID), let to = roof(link.destinationPlotID) else { continue }
            let a = IsoProjection.project(from.x, from.y, from.z + 0.35)
            let b = IsoProjection.project(to.x, to.y, to.z + 0.35)
            let seed = Double(Self.byteHash(link.jobID) & 15) / 16
            let span = hypot(b.x - a.x, b.y - a.y)
            let crest = CGPoint(x: (a.x + b.x) / 2,
                                y: min(a.y, b.y) - min(104, 9 + span * 0.18) * (0.85 + 0.35 * seed))
            let width = max(1, abs(a.x - b.x))
            let bounds = CGRect(x: min(a.x, b.x), y: crest.y, width: width, height: max(a.y, b.y) - crest.y)
                .insetBy(dx: -5, dy: -5)
            // Don't draw a disconnected arc across a zoomed street. At
            // least one of the linked rooftops must be in the viewport.
            guard plan.viewport.contains(a) || plan.viewport.contains(b) else { continue }
            let curve = CityHitCurve(start: a, control: crest, end: b)
            let id = "telemetry-link-\(link.jobID)-\(link.sourcePlotID)-\(link.destinationPlotID)"
            queue.enqueue(.init(id: id, layer: .aerial, anchor: from, sortKey: from.x + from.y,
                                screenBounds: bounds)) { ctx in
                if let hitSink {
                    hitSink.record(.init(id: id, layer: .aerial, anchor: from, sortKey: from.x + from.y,
                                         projectedVisualBounds: bounds, hitTarget: .telemetryLink(link.jobID)), curve: curve)
                }
                var trail = Path(), packets = Path(), sparks = Path()
                let grid = CityPixelGrid.detail
                let count = min(48, max(8, Int(span / (grid.pitch * 9))))
                for tick in 0..<count {
                    let x = CGFloat(tick) / CGFloat(count)
                    let y = (CGFloat(tick) + 0.61) / CGFloat(count)
                    grid.addLine(&trail, from: curve.point(at: x), to: curve.point(at: y))
                }
                CityFantasyFX.fill(&ctx, trail, 0x88CFFA, 0.4 + 0.28 * night)
                for index in 0..<3 {
                    let t = CGFloat(CityWorldDirector.positiveRemainder(
                        (reduceMotion ? 0.12 : time * 0.48) + seed + Double(index) / 3, 1))
                    let p = curve.point(at: t)
                    grid.addCell(&packets, at: p, cells: 2)
                    grid.addCell(&sparks, at: p)
                }
                CityFantasyFX.fill(&ctx, packets, 0x78C7FA, 0.9)
                CityFantasyFX.fill(&ctx, sparks, 0xF4FAFF, 1)
            }
        }
    }

    private func enqueueStaleVeil(queue: inout CityLiveQueue, plot: CityPlot, time: Double, night: Double) {
        let lift = plot.isCivic ? sitePose(for: plot).lift : 0
        let anchor = CityWorldAnchor(x: plot.x + plot.w * 0.48, y: plot.y + plot.d * 0.65, z: 1.5 + lift)
        let center = IsoProjection.project(anchor.x, anchor.y, anchor.z)
        let width = (plot.w + plot.d) * IsoProjection.s * 0.65
        let height = 0.23 * width
        let bounds = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        queue.enqueue(.init(id: "telemetry-stale-\(plot.id)", layer: .aerial, anchor: anchor,
                            sortKey: plot.x + plot.y, screenBounds: bounds.insetBy(dx: -12, dy: -6))) { ctx in
            let mist = CityFantasyFX.color(night > 0.4 ? 0xB5CCD9 : 0xD9EAF0)
            for index in 0..<3 {
                let drift = reduceMotion ? 0 : sin(time * 0.34 + Double(index) * 1.8)
                let relative = CGFloat(index - 1) * 0.15 + CGFloat(drift) * 0.08
                let p = CGPoint(x: center.x + width * relative,
                                y: center.y + height * (CGFloat(index - 1) * 0.26 + CGFloat(drift) * 0.10))
                let radius = width * (index == 1 ? 0.42 : 0.36)
                CityPixelGrid.wash(&ctx, at: p, rx: radius, ry: height * 0.34,
                                   color: mist.opacity(index == 1 ? 0.30 : 0.21))
            }
        }
    }

    /// Per-node mood: hot steam, power faults, and civic crystal traffic.
    func enqueueNodeMoodFX(
        queue: inout CityLiveQueue,
        mood: ClusterMood,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        time: TimeInterval,
        band: ZoomBand
    ) {
        for plot in plan.visiblePlots {
            guard !power.brownout(plot.id) else { continue }
            if plot.isCivic {
                continue
            }
            let tier = ruinTier(for: plot)
            if tier == .quarantined, let curb = CityVoxelRuins.barricadeAnchor(for: plot, occupancy: staticPaths.occupancy) {
                enqueueHazardBarricade(queue: &queue, x: curb.x, y: curb.y, sample: sample, time: time)
            }
            guard tier?.dark != true, let node = mood.nodesByPlotID[plot.id] else { continue }
            let failure = power.failure(plot.id)
            let slot = mood.slotTelemetry(plotID: plot.id)
            let cooling = tier == nil && telemetry?[plot.id]?.isStalled != true && CityBlockPower.cooling(
                temperature: slot?.temperatureCelsius, utilization: slot?.utilizationPercent)
            guard cooling || failure != nil else { continue }
            guard let tower = eraHost(for: plot) ?? visiblePavilions(for: plot).first else { continue }
            let roofBase = CityVoxelBuildings.roofAnchor(plot: plot, building: tower)
            let roof = IsoProjection.project(roofBase.x, roofBase.y, roofBase.z)
            let roofZ = roofBase.z
            // Sits on the tower's roof: z-separated from the tower below,
            // and its footprint makes anything in front of the tower front
            // of the FX too.
            queue.add(
                box: CityWorldBox(x: plot.x + tower.ox, y: plot.y + tower.oy, w: tower.bw, d: tower.bd, z0: roofZ, z1: roofZ + 8),
                screenBounds: nil,
                priority: plot.x + plot.y + 0.1
            ) { [self] ctx in
                if cooling || failure != nil {
                    drawRoofEvent(&ctx, anchor: roofBase, failure: failure, sample: sample, time: time, wind: mood.wind)
                }
                if node.hasDome && cooling && failure == nil {
                    CityWeatherFX.drawDomeArcs(
                        context: &ctx,
                        center: CGPoint(x: roof.x, y: roof.y - 4),
                        radius: band == .province ? 14 : 22,
                        time: time
                    )
                }
            }
        }
    }

    /// One depth item for each outside citizen, whether on a route or
    /// at an activity, with its actual animation pose and world anchor.
    func enqueueAgents(
        queue: inout CityLiveQueue,
        frames: [CityAgentFrame],
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        date: Date,
        policy: CityWorldPolicy,
        lod: CityDetailLevel? = nil, hitSink: CitySceneHitSink? = nil
    ) {
        guard let voxelFrame else { return }
        let visible = plan.visibleRect.insetBy(dx: -12, dy: -16)
        let caster = shadowPainter(voxelFrame.lighting)
        let scenicOpacity = lod.map(Self.dynamicActorOpacity) ?? 1
        for frame in frames where frame.activity != .watercraft && !frame.shelteredIndoors {
            if frame.seatedCamper && frame.state == .sit && !policy.campersOutside { continue }
            let foot = IsoProjection.project(frame.x, frame.y, frame.z)
            guard visible.contains(foot) else { continue }
            let activityOpacity: Double = switch frame.activity {
            case .picnic, .kite, .dogWalk, .ballGame, .gardening, .cafe: scenicOpacity
            case .scaffold, .telemetry: plan.band == .province ? 0 : 1
            case .watercraft, .worksQueue, nil: 1
            }
            let opacity = frame.opacity * activityOpacity
            guard opacity > 0 else { continue }
            let emote = frame.state == .barkCorgi ? "emote.alarm" :
                frame.emote == "emote.alarm" ? frame.emote
                : telemetryQueueEmote(jobID: frame.pendingJobID) ?? frame.emote
            let elevated = frame.activity == .scaffold || frame.afloat
            let bridgeZ = elevated ? 0 : CityBridge.shared.surfaceZ(at: CGPoint(x: frame.x, y: frame.y))
            let id: String? = if elevated { nil }
                else if bridgeZ > 0 { CityBridgeArtwork.receiverID }
                else { receiver(x: frame.x, y: frame.y, z: frame.z, plan: plan) }
            let floorZ = bridgeZ > 0 ? bridgeZ : id != nil ? CityScale.plotSlabHeight : 0
            let lift = max(0, frame.z - floorZ)
            let actor = CityVoxelActors(agent: frame, field: voxelFrame, reduceMotion: reduceMotion)
            let cradle = frame.scaffoldLift
            let center = CGPoint(x: frame.x, y: frame.y)
            let box: CityWorldBox
            if let cradle {
                voxelFrame.occupiedHoists[cradle.shaft] = cradle
                let extent = max(cradle.deck.width, cradle.deck.height) / 2
                box = .around(x: frame.x, y: frame.y, radius: extent, z0: frame.z - CityScale.world(4),
                              z1: frame.z + CityScale.world(CityVoxelProps.hoistHeadroom))
            } else {
                box = actor.worldBox(at: center, surfaceZ: frame.z)
            }
            let bounds = cradle == nil ? actor.bounds(at: foot) : box.projectedBounds
            let entity = CitySceneEntity(id: "agent-\(frame.id)", layer: frame.afloat ? .aerial : .world,
                                         anchor: .init(x: frame.x, y: frame.y, z: frame.z), sortKey: frame.x + frame.y,
                                         box: box, screenBounds: bounds, projectedVisualBounds: bounds,
                                         hitTarget: .agent(frame.id), minimumHitRadius: 8)
            if !elevated {
                queue.shadows.add(on: id) { ctx in
                    caster.drawVoxelActor(actor, context: &ctx, at: foot, date: date, sample: sample,
                                          surfaceZ: floorZ, lift: lift, opacity: opacity)
                }
            }
            queue.enqueue(entity) { [self] ctx in
                if let cradle {
                    var canvas = ctx
                    canvas.opacity *= opacity
                    drawScaffoldCradle(context: &canvas, lift: cradle, rider: actor)
                    if let emote {
                        drawEmoteBubble(key: emote, context: &canvas, at: foot, aboveWorldHeight: actor.height,
                                        date: date, sample: sample, phaseSeed: frame.animationPhase)
                    }
                } else {
                    drawVoxelActor(actor, context: &ctx, at: foot, date: date, sample: sample,
                                   surfaceZ: frame.z, opacity: opacity, emote: emote, phase: frame.animationPhase,
                                   hitSink: hitSink, hit: entity)
                }
                Self.drawAgentEffect(frame.effect, in: &ctx, at: foot, seed: frame.appearanceSeed, opacity: opacity)
            }
        }
    }

    private static func drawAgentEffect(_ effect: CityAgentEffect?, in context: inout GraphicsContext,
                                        at foot: CGPoint, seed: Int, opacity: Double) {
        guard let effect else { return }
        var canvas = context
        canvas.opacity *= opacity
        switch effect {
        case let .mutation(progress):
            let p = CGFloat(min(max(progress, 0), 1))
            guard p < 1 else { return }
            var vapor = Path(), sparks = Path()
            for i in 0..<9 {
                let a = CGFloat(i) * (2 * .pi / 9) + CGFloat(seed & 7) * 0.45 + p
                let radius = 0.5 + 2.3 * p
                let point = CGPoint(x: foot.x + cos(a) * radius, y: foot.y - (1.3 + sin(a) * 0.5) * radius)
                CityFantasyFX.addTexel(&vapor, point, i & 1 == 0 ? 3 : 2)
                CityFantasyFX.addTexel(&sparks, CGPoint(x: point.x, y: point.y - 0.45), 1)
            }
            CityFantasyFX.fill(&canvas, vapor, 0x72846B, Double(1 - p) * 0.78)
            CityFantasyFX.fill(&canvas, sparks, 0xD9CD90, Double(1 - p) * 0.85)
        case let .restoration(progress):
            CityFantasyFX.drawPoof(context: &canvas, at: foot, progress: progress, seed: seed & 31)
        }
    }

    /// World-space ambient motes and screen-space rain and storm lightning.
    func drawMoodSky(
        worldContext: inout GraphicsContext,
        screenContext: inout GraphicsContext,
        size: CGSize,
        mood: ClusterMood,
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        time: TimeInterval,
        policy: CityWorldPolicy,
        flash: Double,
        lightningTargets: (CGPoint?, CGPoint?)
    ) {
        // Motes are budgeted per screen (40 anchor trees in view), so pick
        // them from the viewport itself rather than the culling rect.
        let anchors = staticPaths.forest.lazy
            .map { CGPoint(x: $0.x, y: $0.y + 0.6) }
            .filter { plan.viewport.contains(IsoProjection.project($0.x, $0.y, 0)) }
            .prefix(40)
        let particles = CityWeatherFX.ambientParticles(
            time: time,
            tier: mood.tier,
            wind: mood.wind,
            wet: policy.wet,
            sample: sample,
            anchors: Array(anchors)
        )
        CityWeatherFX.drawAmbientParticles(particles, in: &worldContext, sample: sample)
        let overcast: Double = switch mood.tier {
        case .storm: 0.045
        case .surge: 0.07
        default: 0
        }
        if overcast > 0 {
            screenContext.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .color(CalmCityStyle.ink.color.opacity(overcast))
            )
        }
        let rain: Double = switch mood.tier {
        case .storm: 1.0
        case .surge: 0.4
        default: 0
        }
        CityWeatherFX.drawRainScreen(context: &screenContext, size: size, time: time, intensity: rain, reduceMotion: reduceMotion)
        CityWeatherFX.drawLightningScreen(
            context: &screenContext,
            size: size,
            flash: flash,
            time: time,
            targets: lightningTargets
        )
    }

    // One clock and draw operation per stack. The phasing is stable for the
    // life of the node; Reduce Motion retains two legible, stationary puffs.
    func enqueueSmoke(queue: inout CityLiveQueue, id: String, x: CGFloat, y: CGFloat, z: CGFloat,
                              period: TimeInterval, phase: TimeInterval, sample: CityPalette.Sample,
                              sortKeyOverride: CGFloat? = nil) {
        let seed = Double(UInt(bitPattern: Self.byteHash("\(id)-smoke-seed")) % 997) / 997
        let tip = IsoProjection.project(x, y, z)
        let descriptor = CitySceneEntity(
            id: "smoke-\(id)", layer: .world, 
            anchor: CityWorldAnchor(x: x, y: y, z: z),
            // Smoke leaves the top of its own stack's box: the large
            // priority only settles that interpenetrating pair.
            sortKey: (sortKeyOverride ?? IsoProjection.sortKey(x: x, y: y)) + 50,
            box: .around(x: x, y: y, radius: 0.3, z0: z, z1: z + 3.2),
            screenBounds: CGRect(x: tip.x - 9, y: tip.y - 32, width: 15, height: 37)
        )
        queue.enqueue(descriptor) { ctx in
            for i in 0..<(reduceMotion ? 2 : 3) {
                let life = reduceMotion ? (i == 0 ? 0.35 : 0.70)
                    : (phase / (3 * period) + Double(i) / 3 + seed).truncatingRemainder(dividingBy: 1)
                let f = CGFloat(life)
                let p = IsoProjection.project(x - f * 1.6, y - f * 0.9, z + f * 3.2)
                let r = 1.1 + f * 2.6
                CityPixelGrid.wash(&ctx, at: p, rx: r, ry: r,
                                   color: CalmCityStyle.paper.color.opacity((1 - life) * (0.50 - 0.22 * sample.night)))
            }
        }
    }

    private static let fallbackShirts: [RGB] = [
        RGB(r: 255, g: 79, b: 161),
        RGB(r: 77, g: 133, b: 242),
        RGB(r: 255, g: 209, b: 64),
        RGB(r: 115, g: 199, b: 89),
        RGB(r: 255, g: 140, b: 51),
    ]

    /// Authored offsets used by both the placement resolver and the crowd.
    nonisolated static let dogWalkOrbit = CGSize(width: 0.9, height: 0.6)
    nonisolated static let dogWalkLead = 0.75
    nonisolated static let dogWalkSpread: CGFloat = 1.1
    nonisolated static let picnicSitters: [(dx: CGFloat, dy: CGFloat, faceX: CGFloat, label: String)] = [
        (0.44, -0.44, -1, "e"),
        (-0.44, 0.44, 1, "w"),
    ]
    nonisolated static let picnicCorgiOffset = CGPoint(x: 0.25, y: 0.85)
    static let gardenBedOffset = CGPoint(x: 0.6, y: 0)
    static let wateringCanOffset = CGPoint(x: 0.2, y: 0.35)
    nonisolated static let ballGameReach: CGFloat = 1.25

    /// Only props live in the scene painter. Each person and corgi has an
    /// independent crowd identity, position and depth item, including on the lawn.
    func enqueueLeisureActivity(
        queue: inout CityLiveQueue, plotID: String, scene: CityWorldDirector.ActivityScene,
        participants: [CityAgentFrame], time: TimeInterval, sample: CityPalette.Sample,
        caster: CityRenderer, opacity: Double, windAllocation: Double
    ) {
        guard opacity > 0 else { return }
        let anchor = CityWorldAnchor(x: scene.x, y: scene.y, z: scene.z)
        let id = "activity-\(plotID)"
        let receiver = scene.z >= CityScale.plotSlabHeight ? plotID : nil
        let target: CityHitTarget = scene.kind == .picnic ? .picnic(plotID) : .activity(scene.kind)

        func prop(_ name: String, _ stackKey: String, _ at: CityWorldAnchor, _ size: CityScale.Extent,
                  angle: Int = 0, hit: CityHitTarget? = nil, build: @escaping () -> CityVoxelStack) {
            let rotated = angle != 0
            let reach = rotated ? hypot(size.length, size.width) / 2 : 0
            let halfX = rotated ? reach : size.length / 2
            let halfY = rotated ? reach : size.width / 2
            let box = CityWorldBox(x: at.x - halfX, y: at.y - halfY, w: halfX * 2, d: halfY * 2,
                                   z0: at.z, z1: at.z + size.height)
            let point = IsoProjection.project(at.x, at.y, at.z)
            queue.shadows.add(on: receiver) { ctx in
                var shadow = ctx
                shadow.opacity *= opacity
                let lift = CityScale.texels(at.z - scene.z)
                caster.drawVoxelShadow(context: &shadow, key: stackKey,
                                       at: IsoProjection.project(at.x, at.y, scene.z), angle: angle,
                                       elevation: lift, build: build)
            }
            queue.enqueue(.init(id: name, anchor: at, sortKey: box.centroidKey, box: box,
                                hitTarget: hit, minimumHitRadius: hit == nil ? 0 : 4)) { ctx in
                var context = ctx
                context.opacity *= opacity
                drawVoxel(context: &context, key: stackKey, at: point, angle: angle, surfaceZ: at.z, build: build)
            }
        }

        switch scene.kind {
        case .picnic:
            let blanket = CityScale.Prop.picnicBlanket
            prop(id, "prop.picnic.blanket.voxel", anchor, blanket, hit: target, build: CityVoxelProps.picnicBlanket)
            let basket = CityWorldAnchor(x: scene.x, y: scene.y, z: scene.z + blanket.height)
            prop("\(id)-basket", "prop.picnic.basket.voxel", basket, CityScale.Prop.picnicBasket,
                 angle: 1, hit: target, build: CityVoxelProps.picnicBasket)
        case .kite:
            guard !storm, voxelFrame?.policy.kitesFlying != false,
                  let flyer = participants.first(where: { $0.activity == .kite && !$0.shelteredIndoors && $0.opacity > 0 })
            else { return }
            let wind = 0.65 + 1.6 * windAllocation
            let seed = Double(Self.byteHash("\(plotID)-kite") & 7)
            let x = scene.x + 1.6 + 1.1 * CGFloat(sin(time * 0.8 * wind + seed))
            let y = scene.y - 0.6
            let z = scene.z + 4.6 + 0.4 * CGFloat(sin(time * 1.7 * wind + seed))
            let size = CityScale.Prop.kite
            let bottom = z - CityScale.world(CityVoxelProps.kiteTailTexels) - size.height / 2
            let extent = size.length / 2
            let box = CityWorldBox.around(x: x, y: y, radius: extent, z0: bottom, z1: z + size.height / 2)
            let visual = box.projectedBounds
            let index = Int(time * 5 * wind) & 3
            let key = "prop.kite.voxel.\(index)"
            queue.shadows.add(on: receiver) { ctx in
                var shadow = ctx
                shadow.opacity *= opacity
                caster.drawVoxelShadow(context: &shadow, key: key, at: IsoProjection.project(x, y, scene.z),
                                       angle: 14, elevation: CityScale.texels(bottom - scene.z)) { CityVoxelProps.kite(frame: index) }
            }
            queue.enqueue(.init(id: id, layer: .aerial, anchor: .init(x: x, y: y, z: z), sortKey: box.centroidKey,
                                box: box, screenBounds: visual, hitTarget: target, minimumHitRadius: 4)) { ctx in
                let hand = IsoProjection.project(flyer.x, flyer.y + CityScale.world(4), flyer.z + CityScale.world(11))
                let knot = IsoProjection.project(x, y, z - CityScale.world(1))
                var string = Path()
                CityPixelGrid(pitch: 2 * CityPixelGrid.texel).addLine(&string, from: hand, to: knot)
                ctx.fill(string, with: .color(outlineInk(sample).opacity(0.75 * opacity)))
                var canvas = ctx
                canvas.opacity *= opacity
                drawVoxel(context: &canvas, key: key,
                          at: IsoProjection.project(x, y, bottom), angle: 14, surfaceZ: bottom) {
                    CityVoxelProps.kite(frame: index)
                }
            }
        case .dogWalk:
            guard let dog = participants.first(where: { $0.archetype == .corgi }),
                  let owner = participants.first(where: { $0.id == dog.partnerID }) else { return }
            let facing = CGFloat(dog.angle ?? 0) * .pi / 8
            let neck = CityScale.world(2)
            let jump = voxelFrame.map { CityVoxelActors(agent: dog, field: $0, reduceMotion: reduceMotion).height - CityScale.corgiHeight } ?? 0
            let hand = IsoProjection.project(owner.x, owner.y, owner.z + CityScale.humanHeight * 0.55)
            let collar = IsoProjection.project(dog.x + cos(facing) * neck, dog.y + sin(facing) * neck,
                                               dog.z + jump + CityScale.world(3))
            let bounds = CGRect(x: min(hand.x, collar.x), y: min(hand.y, collar.y),
                                width: abs(hand.x - collar.x), height: abs(hand.y - collar.y)).insetBy(dx: -0.5, dy: -0.5)
            var leash = Path()
            CityFantasyFX.addThread(&leash, from: hand, to: collar)
            queue.enqueue(.init(id: "\(id)-leash", anchor: anchor, sortKey: min(dog.x + dog.y, owner.x + owner.y),
                                screenBounds: bounds)) { ctx in
                ctx.fill(leash, with: .color(outlineInk(sample).opacity(0.8 * opacity)))
            }
        case .ballGame:
            guard participants.count == 2 else { return }
            let cycle = CityWorldDirector.positiveRemainder(time * 0.55, 1)
            let t = reduceMotion ? 0.5 : CGFloat(1 - abs(2 * cycle - 1))
            let a = participants[0], b = participants[1]
            let west = a.x < b.x ? a : b
            let east = a.x < b.x ? b : a
            let x = west.x + t * (east.x - west.x)
            let y = west.y + t * (east.y - west.y)
            let z = scene.z + 0.36 + 5 * t * (1 - t)
            let radius = CityScale.Prop.playBall.height / 2
            let bottom = z - radius
            prop(id, "prop.playball", .init(x: x, y: y, z: bottom), CityScale.Prop.playBall, hit: target, build: CityVoxelProps.playBall)
        case .gardening:
            let bed = CityWorldAnchor(x: scene.x + Self.gardenBedOffset.x, y: scene.y + Self.gardenBedOffset.y, z: scene.z)
            let size = CityScale.Prop.gardenBed
            let can = CityWorldAnchor(x: scene.x + Self.wateringCanOffset.x,
                                      y: scene.y + Self.wateringCanOffset.y, z: scene.z)
            prop("\(id)-can", "prop.wateringcan", can, CityScale.Prop.wateringCan, angle: 1, build: CityVoxelProps.wateringCan)
            prop(id, "prop.gardenbed", bed, size, hit: target, build: CityVoxelProps.gardenBed)
        }
    }
}

/// One shared station field for retained lily pads and live reeds/ripples.
enum CityRiverLife {
    static let stations: [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat, hash: UInt)] = {
        let river = CityScape.riverStations
        var result: [(index: Int, s: CGFloat, x: CGFloat, y: CGFloat, hash: UInt)] = []
        var nextMark: CGFloat = 0
        var travelled: CGFloat = 0
        for (a, b) in zip(river, river.dropFirst()) {
            let segment = hypot(b.x - a.x, b.y - a.y)
            while segment > 0, travelled + segment >= nextMark {
                let t = (nextMark - travelled) / segment
                let index = result.count
                result.append((
                    index: index,
                    s: a.s + (b.s - a.s) * t,
                    x: a.x + (b.x - a.x) * t,
                    y: a.y + (b.y - a.y) * t,
                    hash: UInt(bitPattern: CityRenderer.byteHash("river-life-\(index)"))
                ))
                nextMark += 2.5
            }
            travelled += segment
        }
        return result
    }()

    /// World-space exclusion for the deck and both dry-land abutments.
    static func isNearBridge(x: CGFloat, y: CGFloat) -> Bool {
        CityBridge.natureClearance.contains(CGPoint(x: x, y: y))
    }

    static let unit = (IsoProjection.s * IsoProjection.s + IsoProjection.fy * IsoProjection.fy).squareRoot()

    /// Hash-jittered open-water lateral offset that stays clear of the island.
    static func openLateral(s: CGFloat, hash: UInt) -> CGFloat {
        let fraction = CGFloat((hash >> 12) % 101) / 101
        var lateral = (fraction - 0.5) * 2 * (CityScape.riverHalfWidth(s) - 1.5)
        let lens = CityScape.riverIslandHalfLens(s)
        if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
            lateral = CityScape.riverIslandLateral - lens - 1.5
        }
        return lateral
    }
}

extension CityRenderer {
    // MARK: - Live river and shared geometry

    private static var cachedWaterShimmer: (step: Int, values: [(distribution: Double, opacity: Double)])?


    private static func waterShimmerValues(for date: Date) -> [(distribution: Double, opacity: Double)] {
        let step = Int(floor(date.timeIntervalSinceReferenceDate / 0.3))
        if let cachedWaterShimmer, cachedWaterShimmer.step == step { return cachedWaterShimmer.values }
        let values = (0..<36).map { index in
            (
                Double(Self.byteHash("shimmer-\(index)-\(step)") & 0xffff) / 65_535,
                Double(Self.byteHash("shimmer-alpha-\(index)-\(step)") & 0xffff) / 65_535
            )
        }
        cachedWaterShimmer = (step, values)
        return values
    }

    /// The two trees on the braided river island, which stand on the water
    /// layer's sand ring.
    nonisolated static let riverIslandTrees: [Tree] = {
        let islandMid = (CityScape.riverIslandRange.lowerBound + CityScape.riverIslandRange.upperBound) / 2
        return [(CGFloat(-1.4), CGFloat(0.8)), (CGFloat(1.6), CGFloat(0.6))].map { offset, size in
            let world = CityScape.riverPoint(islandMid + offset * 0.012, lateral: CityScape.riverIslandLateral + offset)
            return Tree(x: world.x, y: world.y, size: size)
        }
    }()

    func drawWaterShimmer(
        context: inout GraphicsContext,
        date: Date,
        sample: CityPalette.Sample,
        speedMultiplier: Double,
        mood: ClusterMood,
        policy: CityWorldPolicy,
        visibleRect: CGRect,
        hitSink: CitySceneHitSink?,
        riverAvoidance: CityRiverAvoidance?,
        cthulhu: CityFantasyFrame.Cthulhu?,
        panicSources: [CGPoint],
        panicElapsed: TimeInterval?
    ) {
        guard CityRenderPolicies.canDrawWaterShimmer(scape.river) else { return }
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let tempoDate = Date(timeIntervalSinceReferenceDate: time * max(0.1, speedMultiplier))
        let visible = visibleRect.insetBy(dx: -6, dy: -3)
        // Voxel water lies in its recessed channel; the camera-side bank
        // hides the strip right under it.
        let waterZ = CityWaterline.surfaceZ
        var water = context
        water.clip(to: waterlineVisibleRegion(height: CityWaterline.surfaceZ + 0.3))
        if let cthulhu {
            drawAbyssWater(context: &water, cthulhu: cthulhu, time: tempoDate.timeIntervalSinceReferenceDate,
                           sample: sample, wind: mood.wind, visible: visible)
            drawAbyssShoreFog(context: &context, cthulhu: cthulhu, time: time, wind: mood.wind, visible: visible)
        } else {
            drawCalmRiverSurface(context: &water, tempoDate: tempoDate, z: waterZ, visibleRect: visible)
            drawVoxelPortRipples(context: &water, time: time, visibleRect: visible)
            if policy.wet {
                drawRiverRain(context: &water, storm: mood.tier == .storm, time: time, z: waterZ + 0.03, sample: sample,
                              visibleRect: visible)
            }
        }
        drawRiverReeds(context: &context, time: time, wind: mood.wind, waterZ: waterZ,
                       sample: sample, visibleRect: visibleRect)
        drawRiverDucks(context: &water, date: date, z: waterZ, sample: sample, speedMultiplier: speedMultiplier,
                       visibleRect: visible,
                       riverAvoidance: riverAvoidance, panicSources: panicSources, panicElapsed: panicElapsed, hitSink: hitSink)
    }

    private func drawCalmRiverSurface(context: inout GraphicsContext, tempoDate: Date, z: CGFloat, visibleRect: CGRect) {
        for (index, value) in Self.waterShimmerValues(for: tempoDate).enumerated() {
            let hash = value.distribution
            guard hash >= 0.5 else { continue }
            let s = (CGFloat(Double(index % 9)) / 9 + CGFloat(hash) * 0.08).truncatingRemainder(dividingBy: 1)
            var lateral = (CGFloat(hash) - 0.5) * 2 * (CityScape.riverHalfWidth(s) - 1.5)
            // Keep sparkle off the island lens.
            let lens = CityScape.riverIslandHalfLens(s)
            if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
                lateral = CityScape.riverIslandLateral - lens - 1.5
            }
            let world = CityScape.riverPoint(s, lateral: lateral)
            guard !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
            let point = IsoProjection.project(world.x, world.y, z + 0.02)
            guard visibleRect.contains(point) else { continue }
            let width = 1.8 + 3.2 * hash
            let grid = CityPixelGrid.effect
            let rect = grid.rect(point.x, point.y, grid.snap(width), grid.pitch)
            let glint = Path(rect)
            context.fill(glint, with: .color(Color(red: 0.745, green: 0.839, blue: 1).opacity(0.08 + 0.26 * value.opacity)))
        }
        drawRiverRippleRings(context: &context, date: tempoDate, z: z + 0.02, visibleRect: visibleRect)
    }

    /// Expanding-fading ripple rings at the hash-picked ripple stations:
    /// two concentric ink rings per station, radius looping 0.3 -> 0.9
    /// world units over 3 s, phased by the station hash. Reduced motion
    /// swaps the loop for a pair of static faint rings.
    private func drawRiverRippleRings(context: inout GraphicsContext, date: Date, z: CGFloat, visibleRect: CGRect) {
        let seconds = date.timeIntervalSinceReferenceDate
        let ink = CalmCityStyle.ink.color
        for station in CityRiverLife.stations {
            let hash = station.hash
            guard hash % 6 == 4 else { continue }
            let world = Self.waterStations[station.index]
            guard !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
            let center = IsoProjection.project(world.x, world.y, z)
            guard visibleRect.contains(center) else { continue }
            if reduceMotion {
                for (radius, opacity) in [(0.5, 0.05), (0.85, 0.03)] as [(CGFloat, Double)] {
                    drawRiverWave(&context, center: center, radius: radius, tint: ink.opacity(opacity))
                }
            } else {
                let phase = seconds / 3 + Double((hash >> 8) % 97) / 97
                for ring in 0..<2 {
                    let progress = CGFloat((phase + Double(ring) * 0.5).truncatingRemainder(dividingBy: 1))
                    let radius = 0.3 + 0.6 * progress
                    let opacity = (ring == 0 ? 0.10 : 0.06) * Double(1 - progress * 0.75)
                    drawRiverWave(&context, center: center, radius: radius, tint: ink.opacity(opacity), phase: ring * 2)
                }
            }
        }
    }

    private static let waterStations = CityRiverLife.stations.map { station in
        let lateral = CityRiverLife.openLateral(s: station.s, hash: station.hash)
        return CityScape.riverPoint(station.s, lateral: lateral)
    }

    private func drawRiverRain(context: inout GraphicsContext, storm: Bool, time: TimeInterval, z: CGFloat,
                               sample: CityPalette.Sample, visibleRect: CGRect) {
        let color = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.68), sample: sample, attenuation: 0.55)
        let visible = visibleRect.insetBy(dx: -5, dy: -3)
        for station in CityRiverLife.stations {
            let hash = station.hash
            guard storm || hash % 3 == 0 else { continue }
            let world = Self.waterStations[station.index]
            let center = IsoProjection.project(world.x, world.y, z)
            guard visible.contains(center), !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
            let period = 0.78 + Double((hash >> 4) % 11) * 0.045
            let cycle = time / period + Double((hash >> 12) % 71) / 71
            let phase = cycle - floor(cycle)
            let radius = CGFloat(0.13 + 0.52 * phase)
            let opacity = (storm ? 0.50 : 0.35) * (1 - phase)
            drawRiverWave(&context, center: center, radius: radius, tint: color.opacity(opacity), phase: Int(hash & 3))
        }
    }

    /// Lagoon water the dinghy keeps to, in world units.
    nonisolated static let rowboatWorldAnchor: CGPoint = {
        let hash = UInt(bitPattern: Self.byteHash("rowboat"))
        let s = 0.85 + CGFloat(hash % 5) * 0.008
        let water = CityScape.riverPoint(s, lateral: (CityScape.riverHalfWidth(s) + CityScape.riverLagoonBulge(s)) * 0.55)
        return CGPoint(x: water.x, y: water.y)
    }()
    nonisolated static let rowboatLoopRadius: CGFloat = 1.1

    private static let riverReeds = CityRiverLife.stations.filter { $0.hash % 6 == 3 }.map { station in
        let side: CGFloat = (station.hash >> 9) % 2 == 0 ? -1 : 1
        let bulge = side > 0 ? CityScape.riverLagoonBulge(station.s) : 0
        let inset: CGFloat = side > 0 ? CityShoreline.bevelRun + 0.45 : 0.55
        let world = CityScape.riverPoint(station.s, lateral: side * (CityScape.riverHalfWidth(station.s) + bulge - inset))
        let stems = (0..<4).map { index in
            let hash = UInt(bitPattern: Self.byteHash("river-life-\(station.index)-reed-\(index)"))
            let spread = (CGFloat((hash >> 4) % 61) / 61 - 0.5) * 0.7
            let height = 0.6 + CGFloat((hash >> 10) % 41) / 41 * 0.4
            return (point: CGPoint(x: world.x, y: world.y + spread), height: height, cattail: hash % 10 < 3)
        }.filter { CityShoreline.isClear(x: $0.point.x, y: $0.point.y, radius: 0.2) }
        return (world: world, stems: stems, phase: Double(station.index) * 0.62)
    }

    private func drawRiverReeds(context: inout GraphicsContext, time: TimeInterval, wind: Double, waterZ: CGFloat,
                                sample: CityPalette.Sample, visibleRect: CGRect) {
        let reed = nightified(CalmCityStyle.spruce, sample: sample, attenuation: 0.8).opacity(0.8)
        let cattail = nightified(Self.mixed(CalmCityStyle.marigold, CalmCityStyle.ink, 0.30), sample: sample, attenuation: 0.8)
        let visible = visibleRect.insetBy(dx: -5, dy: -8)
        var stems = Path(), heads = Path()
        for clump in Self.riverReeds {
            let world = clump.world
            guard visible.contains(IsoProjection.project(world.x, world.y, waterZ)) else { continue }
            let breeze = reduceMotion ? 0.6 : 0.63 + 0.37 * sin(time * 2.2 + clump.phase)
            let lean = CGFloat(0.035 + (0.09 + 0.38 * wind) * breeze)
            for stem in clump.stems {
                let point = stem.point, height = stem.height
                let tip = IsoProjection.project(point.x + lean * height, point.y + 0.035 * height, waterZ + height)
                stems.move(to: IsoProjection.project(point.x, point.y, waterZ))
                stems.addLine(to: tip)
                if stem.cattail {
                    heads.addEllipse(in: CGRect(x: tip.x - 0.55, y: tip.y - 2.1, width: 1.1, height: 2.2))
                }
            }
        }
        if !stems.isEmpty { context.stroke(stems, with: .color(reed), lineWidth: 0.7) }
        if !heads.isEmpty { context.fill(heads, with: .color(cattail)) }
    }

    /// Ground-plane circle of `radius` world units as a screen-space ellipse rect.
    private func drawRiverWave(_ context: inout GraphicsContext, center: CGPoint, radius: CGFloat,
                               tint: Color, phase: Int = 0) {
        let bounds = riverLifeRingRect(center: center, radius: radius)
        var wave = Path()
        CityPixelGrid.detail.addRing(&wave, at: center, rx: bounds.width / 2, ry: bounds.height / 2, phase: phase)
        context.fill(wave, with: .color(tint))
    }

    private func riverLifeRingRect(center: CGPoint, radius: CGFloat) -> CGRect {
        let rx = radius * IsoProjection.s * 1.414_213_562
        let ry = radius * IsoProjection.fy * 1.414_213_562
        return CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
    }

    nonisolated static let riverDuckCount = 3
    private nonisolated static let riverDuckLaneFractions = (0..<riverDuckCount).map { duck in
        let hash = UInt(bitPattern: byteHash("river-duck-\(duck)"))
        return CGFloat((hash >> 6) % 81) / 81 - 0.5
    }

    /// Duck `duck`'s hashed lane at flow `s`: its share of the channel
    /// width, kept off the island. Fantasy placement keeps clear of it.
    nonisolated static func riverDuckLateral(_ duck: Int, s: CGFloat) -> CGFloat {
        var lateral = riverDuckLaneFractions[duck] * (CityScape.riverHalfWidth(s) - 2)
        let lens = CityScape.riverIslandHalfLens(s)
        if lens > 0, lateral > CityScape.riverIslandLateral - lens - 1 {
            lateral = CityScape.riverIslandLateral - lens - 1.5
        }
        return lateral
    }

    static func duckStation(_ duck: Int, seconds: Double, avoidance: CityRiverAvoidance?) -> CGFloat {
        let phase = CGFloat((Double(duck) / 3 + seconds * 0.004).truncatingRemainder(dividingBy: 1))
        return avoidance?.duckStation(phase) ?? phase
    }

    static func duckPosition(_ duck: Int, station: CGFloat, avoidance: CityRiverAvoidance?) -> CGPoint {
        let lateral = riverDuckLateral(duck, s: station)
        if let avoidance { return avoidance.position(station: station, lateral: lateral, bankClearance: 1.5) }
        let p = CityScape.riverPoint(station, lateral: lateral)
        return CGPoint(x: p.x, y: p.y)
    }

    /// Three toy ducks drifting slowly down-river, each on its own hashed
    /// lane: paper body, head dot ahead along the travel direction, tiny
    /// marigold beak, and a soft fading V wake. The drift loops the river
    /// in ~250 s; reduced motion freezes the flock at evenly spaced
    /// stations. The bridge deck hides the corridor stretch, so a duck
    /// under it is skipped like the sparkle. Ducks darken slightly toward
    /// dusk (ink mix scaled by the night amount).
    private func drawRiverDucks(
        context: inout GraphicsContext,
        date: Date,
        z: CGFloat,
        sample: CityPalette.Sample,
        speedMultiplier: Double,
        visibleRect: CGRect,
        riverAvoidance: CityRiverAvoidance?,
        panicSources: [CGPoint],
        panicElapsed: TimeInterval?,
        hitSink: CitySceneHitSink?
    ) {
        let driftTempo = max(0.1, speedMultiplier)
        let seconds = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate * driftTempo
        let startle = reduceMotion ? 0 : Self.panicWave(elapsed: panicElapsed, duration: 4.5)
        let unit = CityRiverLife.unit
        let wakeColor = Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.5).color
        let duckSize = CityScale.Watercraft.duck
        let tail = duckSize.length / 2
        for duck in 0..<Self.riverDuckCount {
            let idleStation = Self.duckStation(duck, seconds: seconds, avoidance: riverAvoidance)
            func waterPoint(_ station: CGFloat) -> CGPoint {
                Self.duckPosition(duck, station: station, avoidance: riverAvoidance)
            }
            let idle = waterPoint(idleStation)
            let panic = startle > 0 ? Self.wildlifePanic(at: idle, sources: panicSources, radius: 86) : nil
            var run: CGFloat = 0
            var direction: CGFloat = 1
            var s = idleStation
            if let panic {
                let next = waterPoint(min(1, idleStation + 0.01))
                let previous = waterPoint(max(0, idleStation - 0.01))
                let along = (next.x - previous.x) * cos(panic.heading) + (next.y - previous.y) * sin(panic.heading)
                direction = along < 0 ? -1 : 1
                run = startle * panic.strength
                s = min(1, max(0, idleStation + direction * run * 0.035))
            }
            let world = panic == nil ? idle : waterPoint(s)
            guard !CityRiverLife.isNearBridge(x: world.x, y: world.y) else { continue }
            let point = IsoProjection.project(world.x, world.y, z)
            guard visibleRect.contains(point) else { continue }
            // Follow the detour with the same sampled heading as the wake.
            let aheadWorld = waterPoint(min(1, max(0, s + direction * 0.01)))
            let behindWorld = waterPoint(min(1, max(0, s - direction * 0.01)))
            let ahead = IsoProjection.project(aheadWorld.x, aheadWorld.y, z)
            let behind = IsoProjection.project(behindWorld.x, behindWorld.y, z)
            let rawDir = CGPoint(x: ahead.x - behind.x, y: ahead.y - behind.y)
            let dirLen = (rawDir.x * rawDir.x + rawDir.y * rawDir.y).squareRoot()
            guard dirLen > 0.001 else { continue }
            let dir = CGPoint(x: rawDir.x / dirLen, y: rawDir.y / dirLen)
            let perp = CGPoint(x: -dir.y, y: dir.x)
            // Soft V wake trailing from the rear, fading outward.
            let rear = CGPoint(x: point.x - dir.x * tail * unit, y: point.y - dir.y * tail * unit)
            let wakeRun = 1 + run * 1.4
            for side in [-1.0, 1.0] as [Double] {
                let sign = CGFloat(side)
                let mid = CGPoint(
                    x: rear.x - dir.x * 0.25 * unit + perp.x * sign * 0.07 * unit,
                    y: rear.y - dir.y * 0.25 * unit + perp.y * sign * 0.07 * unit
                )
                let tip = CGPoint(
                    x: rear.x - dir.x * 0.5 * unit * wakeRun + perp.x * sign * 0.18 * unit,
                    y: rear.y - dir.y * 0.5 * unit * wakeRun + perp.y * sign * 0.18 * unit
                )
                let grid = CityPixelGrid.detail
                var wake = Path(), faint = Path()
                grid.addLine(&wake, from: rear, to: mid)
                grid.addLine(&faint, from: mid, to: tip)
                context.fill(wake, with: .color(wakeColor.opacity(0.5)))
                context.fill(faint, with: .color(wakeColor.opacity(0.2)))
            }
            func recordDuck(_ bounds: CGRect) {
                hitSink?.record(.init(id: "river-duck-\(duck)", anchor: .init(x: world.x, y: world.y, z: z),
                                      sortKey: IsoProjection.sortKey(x: world.x, y: world.y), projectedVisualBounds: bounds,
                                      hitTarget: .duck(duck), minimumHitRadius: 5))
            }
            let heading = atan2(aheadWorld.y - behindWorld.y, aheadWorld.x - behindWorld.x)
            let angle = CityVoxelStack.angleStep(heading: heading)
            let bob = reduceMotion ? 0 : CGFloat(sin(seconds * 3.2 + Double(duck) * 1.9)) * (0.012 + run * 0.012)
            let anchor = IsoProjection.project(world.x, world.y, z + bob)
            let drake = duck.isMultiple(of: 2)
            drawVoxel(context: &context, key: drake ? "river.duck.drake" : "river.duck.hen",
                      at: anchor, angle: angle, surfaceZ: z + bob, nearbyLights: false) {
                CityVoxelWatercraft.duck(drake: drake)
            }
            if hitSink != nil {
                recordDuck(CityWorldBox.around(x: world.x, y: world.y, radius: hypot(duckSize.length, duckSize.width) / 2,
                                             z0: z + bob, z1: z + bob + duckSize.height).projectedBounds)
            }
            continue
        }
    }

}

// MARK: - Bank profile and clipping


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

extension CityRenderer {
    func drawUFOBeam(context: inout GraphicsContext, event: CityWorldDirector.UFOEvent,
                     sample: CityPalette.Sample, band: ZoomBand) {
        guard event.beam > 0 else { return }
        let receiver = IsoProjection.project(event.x, event.y, 0.04)
        let emitter = IsoProjection.project(event.x, event.y, max(1, CityVoxelAerial.ufoBox(event).minZ))
        let bottomRadius = (band == .province ? 10.5 : 6.2) * (0.75 + 0.5 * event.beam) * IsoProjection.s / sqrt(2)
        let topRadius = IsoProjection.s * 0.8
        let strength = Double(event.beam) * (0.34 + 0.21 * sample.night)
        let tint = event.tint.pigment.color
        CityPixelGrid.wash(&context, at: receiver, rx: bottomRadius,
                           ry: bottomRadius * IsoProjection.fy / IsoProjection.s, color: tint.opacity(strength * 0.55))
        let grid = CityPixelGrid.effect
        grid.fillShaft(&context, from: emitter, to: receiver,
                       near: .init(dx: topRadius, dy: 0), far: .init(dx: bottomRadius, dy: 0),
                       color: tint, bands: [1, 0.72, 0.50, 0.32, 0.20].map { $0 * strength })
        grid.fillShaft(&context, from: emitter, to: receiver,
                       near: .init(dx: topRadius * 0.48, dy: 0), far: .init(dx: bottomRadius * 0.42, dy: 0),
                       color: CalmCityStyle.paper.color, bands: [strength * 0.64, strength * 0.31, strength * 0.12, 0, 0])
    }

    func drawUFOHull(context: inout GraphicsContext, event: CityWorldDirector.UFOEvent, date: Date, sample: CityPalette.Sample) {
        let phase = CityVoxelAerial.ufoFrame(at: date, reduceMotion: reduceMotion)
        let origin = IsoProjection.project(event.x, event.y, event.altitude)
        drawVoxel(context: &context, key: "ufo-voxel-hull", at: origin, surfaceZ: event.altitude,
                  scale: CityVoxelAerial.scale, nearbyLights: false, build: CityVoxelAerial.ufoHull)
        drawVoxel(context: &context, key: "ufo-voxel-beacons-\(phase)", at: origin, surfaceZ: event.altitude,
                  scale: CityVoxelAerial.scale, nearbyLights: false) { CityVoxelAerial.ufoBeacons(frame: phase) }
        let nightGlow = CityWorldPolicy.smoothstep(0.24, 0.82, sample.night)
        var tinted = context
        tinted.opacity *= 0.70 + 0.14 * nightGlow
        drawVoxel(context: &tinted, key: "ufo-voxel-canopy", at: origin, surfaceZ: event.altitude,
                  scale: CityVoxelAerial.scale, nearbyLights: false, build: CityVoxelAerial.ufoCanopy)
        guard nightGlow > 0 else { return }
        var glow = context
        glow.blendMode = .screen
        let dome = IsoProjection.project(event.x, event.y, event.altitude + CityVoxelAerial.world(65))
        CityPixelGrid.wash(&glow, at: dome, rx: 20, ry: 16,
                           color: Color(red: 0.23, green: 0.81, blue: 0.94).opacity(0.31 * nightGlow))
        let beaconZ = event.altitude + CityVoxelAerial.world(CityVoxelAerial.ufoBeaconZ)
        for (index, socket) in CityVoxelAerial.ufoSockets.enumerated() where socket.x + socket.y >= 0 {
            let center = IsoProjection.project(event.x + CityVoxelAerial.world(socket.x),
                                               event.y + CityVoxelAerial.world(socket.y), beaconZ)
            let pigment = index.isMultiple(of: 2) ? CityWorldDirector.UFOBeamTint.cyan : .amber
            let pulse = Double(CityVoxelAerial.beaconPulse(index, frame: phase)) / 255
            CityPixelGrid.wash(&glow, at: center, rx: 2.8, ry: 2.2,
                               color: pigment.pigment.color.opacity((0.18 + 0.44 * pulse) * nightGlow))
        }
    }

    static func balloonAnchor(model: CityWorldDirector.Balloon, bounds: CGRect) -> CityWorldAnchor {
        let progress = (model.x + 10) / 180
        return .init(x: bounds.minX + (0.12 + 0.76 * progress) * bounds.width,
                     y: bounds.minY + (0.78 - 0.56 * progress) * bounds.height + model.sway * 1.8,
                     z: model.z + model.bob + 2.2 - 5 * 1.45)
    }

    func drawFlightShadow(context: inout GraphicsContext, caster: CityRenderer, lighting: CityLighting.Sample,
                          visible: CGRect, x: CGFloat, y: CGFloat, altitude: CGFloat, key: String,
                          build: () -> CityVoxelStack) {
        guard lighting.shadowOpacity > 0 else { return }
        let margin = CityLighting.castShadowMargin(height: altitude + 10)
        let anchor = IsoProjection.project(x, y)
        guard visible.insetBy(dx: -margin.width - 50, dy: -margin.height - 50).contains(anchor) else { return }
        var ink = context
        ink.opacity *= lighting.shadowOpacity
        let scale = CityVoxelAerial.scale
        caster.drawVoxelShadow(context: &ink, key: key, at: anchor, scale: scale,
                               elevation: CityScale.texels(altitude / scale), layer: .opaqueCast, build: build)
    }

    func drawVoxelBalloon(context: inout GraphicsContext, balloon: CityWorldDirector.Balloon,
                          anchor: CityWorldAnchor, phase: Int, date: Date, sample: CityPalette.Sample) {
        let origin = IsoProjection.project(anchor.x, anchor.y, anchor.z)
        drawVoxel(context: &context, key: "balloon-voxel-\(phase)", at: origin, surfaceZ: anchor.z,
                  scale: CityVoxelAerial.scale, nearbyLights: false) { CityVoxelAerial.balloon(frame: phase) }
        let glow = CityWorldPolicy.smoothstep(0.22, 0.70, sample.night) * (0.30 + 0.24 * balloon.burner)
        let burner = IsoProjection.project(anchor.x, anchor.y, anchor.z + CityVoxelAerial.world(CityVoxelAerial.balloonBurnerZ))
        if glow > 0 {
            CityPixelGrid.wash(&context, at: burner, rx: 4.5, ry: 6.5,
                               color: Color(red: 1, green: 0.65, blue: 0.28).opacity(glow))
        }
        let basket = IsoProjection.project(anchor.x, anchor.y, anchor.z + CityVoxelAerial.world(12))
        let grid = CityPixelGrid.detail
        if let progress = balloon.burnerProgress {
            let t = reduceMotion ? 0.45 : progress
            for index in 0..<9 {
                let fraction = Double(index) / 8
                let x = basket.x + CGFloat((fraction - 0.5) * t * 46 + balloon.wind * t * 15 + sin(fraction * 20 + t * 15) * 3)
                let y = basket.y + CGFloat(t * t * (14 + 20 * fraction) - sin(t * .pi) * 8)
                let color = index.isMultiple(of: 2) ? CalmCityStyle.coral : CalmCityStyle.marigold
                context.fill(Path(grid.rect(x, y, grid.pitch * 3, grid.pitch * 2)), with: .color(color.color.opacity(sin(t * .pi) * 0.95)))
            }
        }
        guard balloon.celebration > 0.01 else { return }
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate * (1 + balloon.wind)
        let tints = [CalmCityStyle.coral, CalmCityStyle.marigold, CalmCityStyle.spruce, CalmCityStyle.lavender, CalmCityStyle.water]
        func pennant(_ index: CGFloat) -> CGPoint {
            let t = index / CGFloat(tints.count)
            let flutter = CGFloat(sin(time * 2.1 + Double(index) * 0.9)) * (0.8 + 2.5 * balloon.wind) * t
            return .init(x: basket.x - t * (24 + 13 * balloon.wind), y: basket.y + 2 + t * (8.5 - 4.5 * balloon.wind) + flutter)
        }
        var cord = Path()
        grid.addPolyline(&cord, (0...tints.count).map { pennant(CGFloat($0)) })
        context.fill(cord, with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.55 * balloon.celebration)))
        for (index, tint) in tints.enumerated() {
            let p = pennant(CGFloat(index) + 0.5)
            let tip = CGPoint(x: p.x, y: p.y + 4.2)
            var flag = Path()
            grid.addWedge(&flag, CGPoint(x: p.x - 2.2, y: p.y), CGPoint(x: p.x + 2.2, y: p.y), tip, tip)
            context.fill(flag, with: .color(nightified(tint, sample: sample).opacity(0.92 * balloon.celebration)))
        }
    }
}

/// Courtyard festival lights: each catenary is one shaded voxel model,
/// shared by equal spans along both street edges.
extension CityRenderer {
    nonisolated static let festivalPoleHeight: CGFloat = 2.3
    nonisolated static let festivalSag: CGFloat = 0.42
    /// String lights switch on once dusk is this deep.
    nonisolated static let festivalNightThreshold = 0.25

    /// Poles stand this far inside the slab rim, so their bases (half 0.14)
    /// stay rim-side of the curb-car strip that ends 0.45 inside the front edge.
    nonisolated static let festivalPoleInset: CGFloat = 0.28

    /// Strands as pole-to-pole spans: front edge (left, middle, right) and
    /// right edge (back, middle, front). Every span starts at its own pole;
    /// only the span closing on the front-right corner also plants that pole.
    nonisolated static func festivalSpans(for plot: CityPlot) -> [(a: CGPoint, b: CGPoint, closes: Bool)] {
        let inset = festivalPoleInset
        let left = plot.x + inset, right = plot.x + plot.w - inset
        let back = plot.y + inset, front = plot.y + plot.d - inset
        let corner = CGPoint(x: right, y: front)
        let frontMiddle = CGPoint(x: (left + right) / 2, y: front)
        let sideMiddle = CGPoint(x: right, y: (back + front) / 2)
        return [
            (CGPoint(x: left, y: front), frontMiddle, false),
            (frontMiddle, corner, true),
            (CGPoint(x: right, y: back), sideMiddle, false),
            (sideMiddle, corner, false),
        ]
    }

    /// Strand brightness in 0...1: plot strength (fading through a wind-down)
    /// times a dusk ramp above the night threshold.
    nonisolated static func festivalGlow(strength: Double, night: Double) -> Double {
        let dusk = min(1, max(0, (night - festivalNightThreshold) / 0.2))
        return min(1, max(0, strength)) * dusk
    }

    func enqueueFestivalLights(queue: inout CityLiveQueue, plan: CityRenderPlan, frame: CityFrameState,
                               sample: CityPalette.Sample, band: ZoomBand) {
        guard let voxelFrame, band != .province, sample.night > Self.festivalNightThreshold,
              !frame.festivalLights.isEmpty else { return }
        let plotZ = CityScale.plotSlabHeight
        let top = plotZ + Self.festivalPoleHeight
        let celebration = frame.directives.celebrationPulse
        let beat = reduceMotion || celebration == 0 ? 0 : voxelFrame.time * 6.5
        for plot in plan.visiblePlots where !plot.isCivic && !power.brownout(plot.id) {
            guard let strength = frame.festivalLights[plot.id] else { continue }
            let glow = Self.festivalGlow(strength: strength, night: sample.night)
            guard glow > 0.01 else { continue }
            let seed = Int(CityRandom.stringHash(plot.id) % 2)
            for (index, span) in Self.festivalSpans(for: plot).enumerated() {
                let box = CityWorldBox(
                    x: min(span.a.x, span.b.x) - 0.12, y: min(span.a.y, span.b.y) - 0.12,
                    w: abs(span.b.x - span.a.x) + 0.24, d: abs(span.b.y - span.a.y) + 0.24,
                    z0: plotZ, z1: top + 0.2
                )
                let bounds = box.projectedBounds.insetBy(dx: -2, dy: -2)
                guard plan.visibleRect.intersects(bounds) else { continue }
                let phase = beat + Double(seed + index) * 1.6
                let twinkle = celebration == 0 ? 0 : celebration * (0.5 + 0.5 * sin(phase))
                let length = CityScale.texels(abs(span.b.x - span.a.x) + abs(span.b.y - span.a.y))
                let angle = span.a.x == span.b.x ? 4 : 0
                let phaseIndex = (seed + index) & 1
                let amber = Int((glow * (1 - 0.35 * twinkle) * 4).rounded())
                let gold = Int((min(1, glow * (1 + 0.45 * twinkle)) * 4).rounded())
                let origin = IsoProjection.project(span.a.x, span.a.y, plotZ)
                queue.enqueue(CitySceneEntity(
                    id: "festival-\(plot.id)-\(index)", layer: .world,
                    anchor: CityWorldAnchor(x: span.a.x, y: span.a.y, z: plotZ), sortKey: box.centroidKey,
                    box: box, projectedVisualBounds: bounds
                )) { context in
                    let key = "festival:\(length):\(span.closes):\(phaseIndex):\(amber):\(gold)"
                    drawVoxel(context: &context, key: key, at: origin, angle: angle, surfaceZ: plotZ,
                              nearbyLights: false) {
                        Self.festivalSpan(length: length, closes: span.closes, phase: phaseIndex,
                                          amber: amber, gold: gold)
                    }
                }
            }
        }
    }

    /// One warm pool per lit edge, under the middle of each strand run.
    func gatherFestivalLights(into field: CityVoxelFrame, plan: CityRenderPlan) {
        guard field.sample.night > Self.festivalNightThreshold, !field.festivalLights.isEmpty else { return }
        for plot in plan.lightPlots where !plot.isCivic && !power.brownout(plot.id) {
            guard let strength = field.festivalLights[plot.id] else { continue }
            let glow = Self.festivalGlow(strength: strength, night: field.sample.night)
            guard glow > 0.01 else { continue }
            let z = Float(CityScale.plotSlabHeight + Self.festivalPoleHeight - Self.festivalSag)
            let inset = Self.festivalPoleInset
            let intensity = Float(glow * (0.85 + 0.30 * field.directives.celebrationPulse))
            field.emit(SIMD3(Float(plot.x + plot.w / 2), Float(plot.y + plot.d - inset), z), 0xffc46a, 3.6, intensity)
            field.emit(SIMD3(Float(plot.x + plot.w - inset), Float(plot.y + plot.d / 2), z), 0xffc46a, 3.6, intensity)
        }
    }

    /// The wire, sockets and hangers share a height function. Merge adjacent
    /// steps so a long horizontal run costs a single rasterized box.
    nonisolated static func festivalSpan(length: Int, closes: Bool, phase: Int,
                                          amber: Int, gold: Int) -> CityVoxelStack {
        var stack = CityVoxelStack()
        let top = CityScale.texels(festivalPoleHeight)
        let sag = CityScale.texels(festivalSag)
        func pole(_ x: Int) {
            stack.box(x - 3, -3, 0, 6, 6, top + 2, 0x885942, material: .wood)
            stack.box(x - 4, -4, 0, 8, 8, 6, 0x554C48, material: .metal)
            stack.box(x - 3, 2, 6, 1, 1, top - 8, 0xA47750, material: .wood)
            stack.box(x - 3, -3, top - 2, 6, 6, 3, 0x715845, material: .metal)
            stack.box(x - 3, -3, top + 2, 6, 6, 2, 0xC59156, material: .wood)
        }
        pole(0)
        if closes { pole(length) }
        func height(_ x: Int) -> Int {
            let t = Double(x) / Double(length)
            return top - 2 * Int((Double(sag * 2) * t * (1 - t)).rounded())
        }
        var start = 0
        while start < length {
            let z = height(start)
            var end = start + 1
            while end < length && height(end) == z { end += 1 }
            // One overlapping texel bonds neighboring risers instead of leaving
            // a corner-only contact at every two-texel change in height.
            let join = end < length ? 1 : 0
            stack.box(start, -1, z - 1, end - start + join, 2, 3, 0x41363A, material: .metal)
            start = end
        }
        let count = max(2, length / CityScale.texels(0.42))
        for index in 1..<count {
            let x = length * index / count
            let z = height(x)
            let warm = (index + phase).isMultiple(of: 2)
            let emission = UInt8((warm ? amber : gold) * 255 / 4)
            stack.box(x - 1, -1, z - 4, 2, 2, 4, 0x675044, material: .metal)
            stack.box(x - 3, -3, z - 8, 6, 6, 4, warm ? 0xFFAF45 : 0xFFDA74,
                      material: .glass, emission: emission)
            stack.box(x - 2, -2, z - 10, 4, 4, 2, warm ? 0xFFC877 : 0xFFF4BB,
                      material: .glass, emission: emission)
        }
        return stack
    }
}

/// Voxel plaza furniture (fountains, vendor carts, café candles) and the
/// warm lights they register with the pixel-lighting field at night.
extension CityRenderer {
    /// Café candles and fountain rim lamps light up from this `night` level.
    static let cafeCandleNight = 0.35
    static let fountainGlowNight = 0.3
    static let fountainShadowKey = "prop.fountain.voxel.0"

    static func fountainFrame(date: Date, speed: Double, phase: Double, reduceMotion: Bool) -> Int {
        guard !reduceMotion else { return 0 }
        let tick = (date.timeIntervalSinceReferenceDate * 3 * speed + phase * 4).rounded(.down)
        return Int(CityWorldDirector.positiveRemainder(tick, Double(CityVoxelProps.fountainFrames)))
    }

    /// Carts alternate between facing along x and along y, plaza by plaza.
    static func cartAngle(plazaIndex: Int) -> Int { plazaIndex.isMultiple(of: 2) ? 0 : 4 }

    func drawVoxelFountain(context: inout GraphicsContext, at foot: CGPoint, surfaceZ: CGFloat, frame: Int,
                           sample: CityPalette.Sample, pressure: Int = 2) {
        let lit = shadowLighting == nil && sample.night >= Self.fountainGlowNight
        let key = frame == 0 && !lit && pressure == 2 ? Self.fountainShadowKey
            : "prop.fountain.voxel.\(frame).\(pressure)\(lit ? ".lit" : "")"
        drawVoxel(context: &context, key: key, at: foot, surfaceZ: surfaceZ) {
            CityVoxelProps.fountain(frame: frame, glow: lit ? 235 : 0, pressure: pressure)
        }
    }

    func drawVoxelCart(context: inout GraphicsContext, at foot: CGPoint, angle: Int, surfaceZ: CGFloat, frame: Int,
                       sample: CityPalette.Sample, bounce: Int = 0) {
        let lit = shadowLighting == nil && sample.night >= Self.cafeCandleNight
        drawVoxel(context: &context, key: "prop.cart.voxel.\(frame).\(bounce)\(lit ? ".lit" : "")", at: foot, angle: angle,
                  surfaceZ: surfaceZ) {
            CityVoxelProps.vendorCart(frame: frame, lantern: lit ? 240 : 0, bounce: bounce)
        }
    }

    /// Fountain basins, cart lanterns, café candles and the bridge lamps.
    func gatherLeisureLights(into field: CityVoxelFrame, visible: CGRect) {
        let night = field.sample.night
        for (index, plaza) in scape.plazas.enumerated() {
            let baseZ = scape.groundZ(x: plaza.x, y: plaza.y)
            if visible.contains(IsoProjection.project(plaza.x, plaza.y, baseZ)) {
                field.emit(SIMD3(Float(plaza.x), Float(plaza.y), Float(baseZ + CityVoxelProps.fountainLightHeight)),
                           CityVoxelProps.fountainLightColor, 4.2, 1.35)
            }
            guard night >= Self.cafeCandleNight,
                  visible.contains(IsoProjection.project(plaza.cart.x, plaza.cart.y, baseZ)) else { continue }
            // The lantern hangs under the awning's front edge, 12.5 texels off the axle.
            let facing = Double(Self.cartAngle(plazaIndex: index)) * .pi / 8
            let reach = CityScale.world(12) + CityScale.world(1) / 2
            let lx = plaza.cart.x - CGFloat(sin(facing)) * reach
            let ly = plaza.cart.y + CGFloat(cos(facing)) * reach
            field.emit(SIMD3(Float(lx), Float(ly), Float(baseZ + CityVoxelProps.cartLanternHeight)),
                       0xFFB860, 3.4, 1.25)
        }
        if night >= Self.cafeCandleNight {
            for plot in scape.plots where (plot.mode == .lit || plot.mode == .half) && ruinTier(for: plot)?.dark != true {
                for shop in plot.shops where shop.kind == .cafe {
                    let table = CityPlacementResolver.cafeSeating(for: shop).table
                    guard !ruinClearsLeisure(at: table) else { continue }
                    let baseZ = scape.groundZ(x: table.x, y: table.y)
                    guard visible.contains(IsoProjection.project(table.x, table.y, baseZ)) else { continue }
                    field.emit(SIMD3(Float(table.x), Float(table.y + CityScale.world(2)),
                                     Float(baseZ + CityScale.Prop.bistroTable.height - CityScale.world(1) / 2)),
                               0xFFB45E, 2.6, 1.05)
                }
            }
        }
        for socket in CityBridge.lampSockets
        where visible.contains(IsoProjection.project(CGFloat(socket.x), CGFloat(socket.y), CGFloat(socket.z))) {
            field.emit(socket, CityBridge.lampLightColor, Float(CityBridge.lampLightRadius),
                       Float(CityBridge.lampLightPower))
        }
        gatherWaterfrontLights(into: field, visible: visible)
    }

    // MARK: Voxel stone bridge

    /// The bridge lamps as fixed model-texel lights around a bridge model
    /// pivot, so passing headlights never re-rasterize the long stamps.
    private static func bridgeLampLights(pivot: SIMD3<Float>) -> [CityPixelLight] {
        let t = Float(CityBridge.modelTexelsPerWorldUnit)
        return CityBridge.lampSockets.map { socket in
            CityPixelLight(position: (socket - pivot) * t, color: CityBridge.lampLightColor,
                           radius: Float(CityBridge.lampLightRadius) * t, intensity: Float(CityBridge.lampLightPower))
        }
    }

    /// The complete bridge casts one light-dependent silhouette on the
    /// recessed surface, clipped by the two banks, not the deck footprint.
    func drawVoxelBridgeSpan(context: inout GraphicsContext, visibleRect: CGRect) {
        guard let voxelFrame else { return }
        let deck = CityBridge.deck
        let waterZ = CityWaterline.surfaceZ
        let margin = CityLighting.castShadowMargin(height: CityBridge.lampBaseZ + CityScale.Prop.streetLamp.height - waterZ)
        guard visibleRect.insetBy(dx: -margin.width, dy: -margin.height).intersects(CityBridgeArtwork.hull.boundingRect) else { return }
        let origin = IsoProjection.project(deck.midX, deck.midY, waterZ)
        let castAlpha = voxelFrame.lighting.geometryKey.castAlpha
        if castAlpha > 0 {
            var water = context
            // Darker on the recessed water than on open paving, while still
            // following the sun, moon and storm opacity of the shared cast.
            water.clip(to: staticPaths.river)
            water.clip(to: staticPaths.river.offsetBy(dx: 0, dy: CityWaterline.screenDrop))
            for shade in CityBridgeArtwork.vaultShade {
                water.fill(shade, with: .color(Self.shadowInk.opacity(0.22)))
            }
            water.opacity *= Double(castAlpha) * 1.36 / 255
            drawVoxelShadow(context: &water, key: "prop.bridge.water", at: origin, layer: .opaqueCast,
                            minimumStride: Int(CityBridge.modelScale), build: CityVoxelProps.bridgeWaterCaster)
        }

        func granite(_ color: RGB) -> Color {
            let stone = voxelFrame.storm ? Self.mixed(color, CalmCityStyle.ink, 0.32) : color
            return nightified(stone, sample: voxelFrame.sample)
        }
        let thresholds = CityBridgeArtwork.thresholds
        context.fill(thresholds.riser, with: .color(granite(RGB(r: 115, g: 106, b: 96))))
        context.fill(thresholds.light, with: .color(granite(RGB(r: 174, g: 165, b: 151))))
        context.fill(thresholds.dark, with: .color(granite(RGB(r: 151, g: 144, b: 135))))

        let pivot = SIMD3(Float(deck.midX), Float(deck.midY), Float(waterZ))
        drawVoxel(context: &context, key: "prop.bridge.span", at: origin, surfaceZ: waterZ,
                  scale: CityBridge.modelScale, extraLights: Self.bridgeLampLights(pivot: pivot), nearbyLights: false) {
            CityVoxelProps.bridgeSpan(aboveWaterOnly: true)
        }
    }

    /// Parapets and the twin lamps over the pier, depth-sorted with the
    /// traffic on the deck and the ferry below.
    func enqueueVoxelBridge(queue: inout CityLiveQueue, visibleRect: CGRect) {
        guard let voxelFrame else { return }
        let deck = CityBridge.deck
        let pd = CityBridge.parapetDepth, waterZ = CityWaterline.surfaceZ
        let capZ = CityBridge.lampBaseZ
        let emissionStep = min(8, Int((voxelFrame.localIntensity * 8).rounded()))
        let lampKey = "prop.lantern.\(emissionStep)"
        let lamp = CityScale.Prop.streetLamp
        for (index, cx) in [deck.minX - pd / 2, CityBridge.faceX - pd / 2].enumerated() {
            let box = CityWorldBox(minX: cx - pd / 2, maxX: cx + pd / 2, minY: deck.minY, maxY: deck.maxY,
                                   minZ: CityBridge.sillZ, maxZ: capZ)
            let bounds = box.projectedBounds.insetBy(dx: -2, dy: -2)
            if visibleRect.intersects(bounds) {
                let foot = IsoProjection.project(cx, deck.midY, waterZ)
                let lights = Self.bridgeLampLights(pivot: SIMD3(Float(cx), Float(deck.midY), Float(waterZ)))
                queue.enqueue(CitySceneEntity(
                    id: "bridge-parapet-\(index)", layer: .world,
                    anchor: CityWorldAnchor(x: cx, y: deck.midY, z: CityBridge.deckCrownZ),
                    sortKey: box.centroidKey, box: box, screenBounds: bounds, projectedVisualBounds: bounds
                )) { [self] ctx in
                    drawVoxel(context: &ctx, key: "prop.bridge.parapet", at: foot, surfaceZ: waterZ,
                              scale: CityBridge.modelScale, extraLights: lights, nearbyLights: false,
                              build: CityVoxelProps.bridgeParapet)
                }
            }
            let socket = CityBridge.lampSockets[index]
            let lx = CGFloat(socket.x), ly = CGFloat(socket.y)
            let lampBox = CityWorldBox.around(x: lx, y: ly, radius: lamp.width / 2, z0: capZ, z1: capZ + lamp.height)
            let lampBounds = lampBox.projectedBounds.insetBy(dx: -2, dy: -2)
            guard visibleRect.intersects(lampBounds) else { continue }
            let lampFoot = IsoProjection.project(lx, ly, capZ)
            queue.enqueue(CitySceneEntity(
                id: "bridge-lamp-\(index)", layer: .world, anchor: CityWorldAnchor(x: lx, y: ly, z: capZ),
                sortKey: lampBox.centroidKey, box: lampBox, screenBounds: lampBounds, projectedVisualBounds: lampBounds
            )) { [self] ctx in
                drawVoxel(context: &ctx, key: lampKey, at: lampFoot, surfaceZ: capZ) {
                    CityVoxelProps.lantern(emission: UInt8(emissionStep * 30))
                }
            }
        }
    }
}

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
        let offset = CityVoxelStack.heroLightOffset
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
              layer != .opaqueCast || lighting.geometryKey.castAlpha > 0,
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

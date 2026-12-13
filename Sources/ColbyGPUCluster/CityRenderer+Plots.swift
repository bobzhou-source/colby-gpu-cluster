import AppKit
import SwiftUI

extension CityRenderer {
    func densityStage(for plot: CityPlot) -> Int {
        densityStages[plot.id] ?? 0
    }

    /// Buildings revealed on this plot at its settled density stage.
    func visiblePavilions(for plot: CityPlot) -> [BuildingSpec] {
        let stage = densityStage(for: plot)
        return plot.buildings.filter { CityDensity.isRevealed($0.revealStage, at: stage) }
    }

    /// The plot's tallest revealed pavilion, but only once every one of its
    /// massing tiers has landed - live smoke and gauges anchor to a finished
    /// chimney mouth, never a rising shell.
    func completedChimneyHost(for plot: CityPlot) -> BuildingSpec? {
        let stage = densityStage(for: plot)
        guard let building = visiblePavilions(for: plot).max(by: { $0.h < $1.h }) else { return nil }
        let tierCount = max(1, building.tiers.count)
        let visible = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tierCount, stage: stage)
        return visible >= tierCount ? building : nil
    }

    /// The tallest fully built pavilion: it carries the plot's era crown
    /// (scaffold, cupola, spire) even while taller towers are still rising.
    func eraHost(for plot: CityPlot) -> BuildingSpec? {
        // Every pavilion asks this each frame: scan in place, no filtered copies.
        // Ties keep the first tallest, as `max(by:)` does.
        let stage = densityStage(for: plot)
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

    func buildingSpriteKey(for plot: CityPlot, buildingIndex: Int) -> String? {
        guard !plot.isCivic else { return nil }
        let district = CityAtlasLayout.kind(for: plot.node)
        let state = CalmCityStyle.buildingState(for: plot)
        let variant = buildingIndex % 3
        return spriteAtlas.firstAvailableKey([
            "building.\(district.rawValue).v\(variant).\(state.rawValue)",
            "building.\(district.rawValue).\(state.rawValue)",
        ])
    }

    nonisolated static let maxBuildingWorldHeight: CGFloat = 20



    static func crownHeight(for building: BuildingSpec, tallest: BuildingSpec?, district: CityDistrict) -> CGFloat {
        (district == .metropolis || district == .large) && building.tiers.count >= 2 && building == tallest ? 0.9 : 0
    }

    static func pavilionWindowIsLit(
        plotID: String,
        building: BuildingSpec,
        sequence: Int,
        t: Double,
        jobPressure: Double
    ) -> Bool {
        let seed = byteHash("\(plotID)-\(building.ox)-\(building.oy)")
        return CityWindows.isLit(
            buildingSeed: seed,
            sequence: sequence,
            t: t,
            load: jobPressure
        )
    }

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

    private static func constructionEase(progress: CGFloat, slot: Int, count: Int) -> CGFloat {
        let delay = count > 1 ? 0.4 * CGFloat(slot) / CGFloat(count - 1) : 0
        let local = min(max((progress - delay) / (1 - delay), 0), 1)
        return local * local * (3 - 2 * local)
    }

    private static func constructionProgress(_ transition: CityWorldSimulation.DensityTransition, at date: Date) -> CGFloat {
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
        speedMultiplier: Double = 1.0,
        shadows: CitySurfaceShadows? = nil
    ) {
        let progress = Self.constructionProgress(transition, at: date)
        let rising = Self.constructionRising(plot: plot, transition: transition)
        if getenv("CITY_CONSTRUCT_DEBUG") != nil {
            FileHandle.standardError.write("construct-debug plot=\(plot.id) buildings=\(plot.buildings.count) rising=\(rising.count) from=\(transition.fromStage) to=\(transition.toStage)\n".data(using: .utf8)!)
        }
        guard !rising.isEmpty else { return }
        if shadowLighting == nil && band != .province {
            for item in rising {
                drawConstructionTape(context: &context, plot: plot, building: item.building, sample: sample, band: band)
            }
        }
        for (slot, item) in rising.enumerated() {
            // Staggered rise: earlier slots break ground first, everyone
            // lands together by the end of the transition window.
            let eased = Self.constructionEase(progress: progress, slot: slot, count: rising.count)
            if renderStyle == .voxel {
                guard let pavilion = risingVoxelPavilion(item, on: plot, transition: transition, eased: eased, sample: sample)
                else { continue }
                var layer = context
                if reduceMotion { layer.opacity = Double(eased) }
                shadows?.rising[plot.id, default: []].append(item.building)
                drawVoxelPavilion(context: &layer, plot: plot, building: item.building, pavilion: pavilion)
                if let site = pavilion.scaffold {
                    drawVoxelScaffold(context: &layer, plot: plot, building: item.building, site: site)
                }
                continue
            }
            let lift = reduceMotion ? item.to : item.from + (item.to - item.from) * eased
            guard lift > 0.01 else { continue }
            if let shadows {
                let b = item.building
                shadows.rising[plot.id, default: []].append(b)
                Self.boxShadow(in: &context, footprint: CGRect(x: plot.x + b.ox, y: plot.y + b.oy, width: b.bw, height: b.bd),
                               height: lift, z: CityScale.plotSlabHeight, lighting: lighting)
                continue
            }
            let base = CalmCityStyle.pavilionBase(facade: item.building.facade)
            let faces = CityPalette.faceColors(base: base, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            let wrapBase = Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.22)
            let wrapFaces = CityPalette.faceColors(base: wrapBase, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            let drawShell: (inout GraphicsContext) -> Void = { ctx in
                outlinedVoxelBox(
                    context: &ctx,
                    x: plot.x + item.building.ox,
                    y: plot.y + item.building.oy,
                    w: item.building.bw,
                    d: item.building.bd,
                    h: lift,
                    top: faces.top.color,
                    se: faces.right.color,
                    sw: faces.left.color,
                    outlineWidth: 0.8,
                    ink: outlineInk(sample)
                )
                // Kraft wrap band on the rising shell: unfinished towers wear
                // a paper cap until their final tier lands.
                if lift > 1.2 {
                    outlinedVoxelBox(
                        context: &ctx,
                        x: plot.x + item.building.ox - 0.05,
                        y: plot.y + item.building.oy - 0.05,
                        w: item.building.bw + 0.1,
                        d: item.building.bd + 0.1,
                        h: lift + 0.1,
                        z0: lift - min(0.85, lift - 0.2),
                        top: wrapFaces.top.color,
                        se: wrapFaces.right.color,
                        sw: wrapFaces.left.color,
                        outlineWidth: 0.5,
                        ink: outlineInk(sample)
                    )
                }
            }
            var layer = context
            layer.translateBy(x: 0, y: -CityScale.plotSlabHeight * IsoProjection.fz)
            if reduceMotion {
                // Reduced motion swaps the vertical rise for a quiet fade-in.
                layer.opacity = Double(eased)
            }
            drawShell(&layer)
        }
        if band != .province {
            if renderStyle == .sprites {
                drawConstructionHammerer(context: &context, plot: plot, rising: rising, date: date, sample: sample)
            }
            drawConstructionSiteProps(context: &context, plot: plot, rising: rising, date: date, sample: sample, speedMultiplier: speedMultiplier)
            if shadowLighting == nil, let craneKey = spriteAtlas.firstAvailableKey(["prop.crane"]),
               let first = rising.first {
                let b = first.building
                let cx = plot.x + b.ox + b.bw + 0.9
                let cy = plot.y + b.oy + 0.4
                let cranePt = IsoProjection.project(cx, cy, CityScale.plotSlabHeight)
                let drawCrane: (inout GraphicsContext) -> Void = { ctx in
                    _ = spriteAtlas.drawAnySprite(
                        key: craneKey,
                        context: &ctx,
                        at: cranePt,
                        time: date.timeIntervalSinceReferenceDate,
                        reduceMotion: reduceMotion,
                        sample: sample,
                        litFraction: 0.25
                    )
                }
                drawCrane(&context)
            }
        }
    }

    private func drawConstructionTape(
        context: inout GraphicsContext,
        plot: CityPlot,
        building: BuildingSpec,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
        // City band halves the stripe count and thickens strokes so the
        // tape survives the smaller on-screen footprint.
        let detailScale: CGFloat = band == .street ? 1 : 1.7
        let bx = plot.x + building.ox
        let by = plot.y + building.oy
        let geometry = CityConstructionTapeGeometry(
            x: bx,
            y: by,
            width: building.bw,
            depth: building.bd,
            piecesPerEdge: band == .street ? 6 : 3
        )
        let ink = nightified(CalmCityStyle.ink, sample: sample).opacity(0.92)
        let yellow = nightified(CalmCityStyle.marigold, sample: sample)
        // Traffic cones guard the taped corners: stacked coral/paper bands
        // read as striped cones from street zoom down to city.
        let coneCoral = nightified(CalmCityStyle.coral, sample: sample)
        let coneStripe = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.05)
        let drawBody: (inout GraphicsContext) -> Void = { ctx in
            for post in geometry.posts {
                let conePoint = IsoProjection.project(post.point.x, post.point.y, renderStyle == .voxel ? post.baseZ : 0.02)
                drawOutlinedVoxelBox(
                    context: &ctx, at: conePoint, w: 0.34, d: 0.34, h: 0.10, z0: 0,
                    top: coneCoral, se: coneCoral.opacity(0.75), sw: coneCoral.opacity(0.58), ink: outlineInk(sample)
                )
                drawOutlinedVoxelBox(
                    context: &ctx, at: conePoint, w: 0.22, d: 0.22, h: 0.09, z0: 0.10,
                    top: coneStripe, se: coneStripe.opacity(0.78), sw: coneStripe.opacity(0.6), ink: outlineInk(sample)
                )
                drawOutlinedVoxelBox(
                    context: &ctx, at: conePoint, w: 0.12, d: 0.12, h: 0.11, z0: 0.19,
                    top: coneCoral, se: coneCoral.opacity(0.78), sw: coneCoral.opacity(0.6), ink: outlineInk(sample)
                )
            }
            for post in geometry.posts {
                stroke(
                    context: &ctx,
                    [
                        IsoProjection.project(post.point.x, post.point.y, post.baseZ),
                        IsoProjection.project(post.point.x, post.point.y, post.topZ),
                    ],
                    color: ink,
                    width: 1.15 * detailScale
                )
            }
            for segment in geometry.tapeSegments {
                stroke(
                    context: &ctx,
                    [
                        IsoProjection.project(segment.start.x, segment.start.y, segment.startZ),
                        IsoProjection.project(segment.end.x, segment.end.y, segment.endZ),
                    ],
                    color: segment.stripe == .yellow ? yellow.opacity(0.98) : ink,
                    width: 1.7 * detailScale
                )
            }
            // Pennant flag on each post top: the flutter sells an active site.
            for (index, post) in geometry.posts.enumerated() {
                let top = IsoProjection.project(post.point.x, post.point.y, post.topZ)
                let flag = nightified(index.isMultiple(of: 2) ? CalmCityStyle.coral : CalmCityStyle.marigold, sample: sample)
                fill(
                    context: &ctx,
                    [
                        CGPoint(x: top.x, y: top.y - 0.5),
                        CGPoint(x: top.x, y: top.y + 0.35),
                        CGPoint(x: top.x + 1.5, y: top.y - 0.05),
                    ],
                    color: flag.opacity(0.95)
                )
            }
        }
        drawBody(&context)
    }


    /// What the hammerer's standing spot must clear on the podium.
    static let hammererBlockers: [CityOccupancy.Tag: CGFloat] = [
        .building: 0.2, .shop: 0.25, .tree: 0.2, .lamp: 0.2, .prop: 0.2, .fixture: 0.2,
        .parkedCar: 0.2, .activity: 0.2, .road: 0.1,
    ]

    /// The hard-hat hammering the first rising shell's south face, with a
    /// cycling dust puff. It stands on the podium, and only where occupancy
    /// is clear; the crew walking the site are `.hoist` agents on the nav
    /// graph. All motion is deterministic from `date` alone.
    private func drawConstructionHammerer(
        context: inout GraphicsContext,
        plot: CityPlot,
        rising: [(building: BuildingSpec, from: CGFloat, to: CGFloat)],
        date: Date,
        sample: CityPalette.Sample
    ) {
        guard let building = rising.first?.building else { return }
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let bx = plot.x + building.ox
        let by = plot.y + building.oy
        let hx = bx + building.bw / 2
        let hy = by + building.bd + 0.62
        guard staticPaths.occupancy.isClear(point: (hx, hy), clearances: Self.hammererBlockers) else { return }
        let baseZ = scape.groundZ(x: hx, y: hy)
        let strike = reduceMotion ? 0 : abs(sin(time * 7.0)) * 0.14
        let hp = IsoProjection.project(hx, hy, baseZ + 0.05 + strike)
        drawWorkerBlob(
            context: &context,
            at: hp,
            heading: CGSize(width: 0, height: -1),
            date: date,
            sample: sample
        )
        if shadowLighting == nil && !reduceMotion {
            let age = CGFloat((time + 0.35).truncatingRemainder(dividingBy: 0.9) / 0.9)
            let puffCenter = IsoProjection.project(hx, by + building.bd - 0.05, baseZ + 0.25)
            let radius = 0.25 + age * 0.85
            let puffRect = CGRect(x: puffCenter.x - radius, y: puffCenter.y - radius * 0.72, width: radius * 2, height: radius * 1.44)
            let puffColor = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.18).opacity(Double(1 - age) * 0.4)
            context.fill(Path(ellipseIn: puffRect), with: .color(puffColor))
        }
    }

    /// Staged site props: a materials pallet with crates beside the first
    /// rising shell, kept to one stack per plot so busy sites stay readable.
    private func drawConstructionSiteProps(
        context: inout GraphicsContext,
        plot: CityPlot,
        rising: [(building: BuildingSpec, from: CGFloat, to: CGFloat)],
        date: Date,
        sample: CityPalette.Sample,
        speedMultiplier: Double = 1.0
    ) {
        guard let first = rising.first else { return }
        let b = first.building
        let pallet = CityScale.Prop.loadingPallet
        let px = min(plot.x + b.ox + b.bw + 0.95, plot.x + plot.w - pallet.length / 2)
        let py = plot.y + b.oy + b.bd * 0.35
        let baseZ = CityWhimsy.plotSlabHeight
        let contact = IsoProjection.project(px, py, baseZ)
        if renderStyle == .voxel {
            drawVoxel(context: &context, key: "prop.loading-pallet", at: contact, surfaceZ: baseZ) {
                CityVoxelProps.loadingPallet()
            }
            return
        }
        if let shadowLighting {
            Self.boxShadow(in: &context, footprint: CGRect(x: px - pallet.length / 2, y: py - pallet.width / 2,
                                                         width: pallet.length, height: pallet.width),
                           height: pallet.height, z: baseZ, lighting: shadowLighting)
            return
        }
        if let hoistKey = spriteAtlas.firstAvailableKey(["prop.hoist.anim", "prop.hoist"]) {
            let hoistPt = contact
            let phaseOffset = Double(abs(Self.byteHash(plot.id)) % 31) * 0.2
            let drawHoist: (inout GraphicsContext) -> Void = { ctx in
                _ = spriteAtlas.drawAnySprite(
                    key: hoistKey,
                    context: &ctx,
                    at: hoistPt,
                    time: date.timeIntervalSinceReferenceDate,
                    phaseOffset: phaseOffset,
                    speedMultiplier: speedMultiplier,
                    reduceMotion: reduceMotion,
                    sample: sample,
                    litFraction: sample.night > 0.2 ? 0.85 : 0.45
                )
            }
            drawHoist(&context)
            return
        }
        let wood = nightified(CalmCityStyle.road, sample: sample, attenuation: 0.05)
        let crate = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.08)
        let ink = outlineInk(sample)
        let drawStack: (inout GraphicsContext) -> Void = { ctx in
            drawOutlinedVoxelBox(
                context: &ctx, at: contact, w: pallet.length, d: pallet.width, h: pallet.height * 0.12, z0: 0,
                top: wood, se: wood.opacity(0.75), sw: wood.opacity(0.58), ink: ink
            )
            drawOutlinedVoxelBox(
                context: &ctx, at: contact, w: pallet.length * 0.66, d: pallet.width * 0.63,
                h: pallet.height * 0.53, z0: pallet.height * 0.12,
                top: crate, se: crate.opacity(0.78), sw: crate.opacity(0.6), ink: ink
            )
            drawOutlinedVoxelBox(
                context: &ctx, at: IsoProjection.project(px + 0.1, py - 0.06, baseZ),
                w: pallet.length * 0.42, d: pallet.width * 0.45, h: pallet.height * 0.35, z0: pallet.height * 0.65,
                top: crate.opacity(0.95), se: crate.opacity(0.7), sw: crate.opacity(0.55), ink: ink
            )
        }
        drawStack(&context)
    }

    /// Blob figure in the construction uniform: hi-vis vest with a
    /// reflective chest band and a hard hat with a brim ring.
    private func drawWorkerBlob(
        context: inout GraphicsContext,
        at point: CGPoint,
        heading: CGSize,
        date: Date,
        sample: CityPalette.Sample
    ) {
        if let workerKey = spriteAtlas.firstAvailableKey(["actor.worker.work"]) {
            if spriteAtlas.drawAnySprite(
                key: workerKey,
                context: &context,
                at: point,
                headingRadians: Double(atan2(heading.height, heading.width)),
                flipX: CityRenderPolicies.shouldMirrorBlob(heading: heading),
                time: date.timeIntervalSinceReferenceDate,
                reduceMotion: reduceMotion,
                sample: sample,
                litFraction: 1.0
            ) {
                return
            }
        }
        let blink = !reduceMotion
            && (date.timeIntervalSinceReferenceDate + 0.6)
                .truncatingRemainder(dividingBy: 3.1) < 0.12
        let heightScale: CGFloat = blink ? 0.90 : 1
        let vest = nightified(CalmCityStyle.marigold, sample: sample)
        let hat = nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.10)
        let ink = outlineInk(sample)
        let skin = Color(red: 0.99, green: 0.80, blue: 0.62)
        var figureContext = context
        if CityRenderPolicies.shouldMirrorBlob(heading: heading) {
            figureContext.concatenate(CGAffineTransform(translationX: point.x, y: 0).scaledBy(x: -1, y: 1).translatedBy(x: -point.x, y: 0))
        }
        let height = CityScale.humanHeight * heightScale
        let bodyHeight = height * 0.625
        let headHeight = height - bodyHeight
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: CityScale.humanShoulder, d: 0.24, h: bodyHeight, z0: 0,
            top: vest, se: vest.opacity(0.75), sw: vest.opacity(0.58), ink: ink
        )
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: 0.30, d: 0.26, h: 0.07, z0: bodyHeight * 0.55,
            top: .white.opacity(0.85), se: .white.opacity(0.65), sw: .white.opacity(0.5), ink: ink
        )
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: 0.19, d: 0.19, h: headHeight, z0: bodyHeight,
            top: hat, se: skin.opacity(0.86), sw: skin.opacity(0.72), ink: ink
        )
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: 0.27, d: 0.27, h: 0.055, z0: bodyHeight + headHeight,
            top: hat, se: hat.opacity(0.75), sw: hat.opacity(0.58), ink: ink
        )
    }

    /// Civic plot as one depth item: the floating sky island (its ground
    /// shadow lives in the ground layer) or the plaza slab with its halls.
    func drawBasePlot(
        context: inout GraphicsContext,
        plot: CityPlot,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        wind: TreeWind?,
        cpuLoad: Double,
        hitSink: CitySceneHitSink?
    ) {
        if plot.isCivic, let islandKey = civicIslandSpriteKey(for: plot) {
            let bucket = Double(plot.cpuBucket ?? 0)
            let floatZ = liveCivicIslandFloatZ(for: plot, time: wind?.date.timeIntervalSinceReferenceDate ?? 0)
            let midX = plot.x + plot.w / 2
            let midY = plot.y + plot.d / 2
            var lifted = context
            lifted.translateBy(x: 0, y: -floatZ * IsoProjection.fz)
            let islandEntry = spriteAtlas.entry(forKey: islandKey)
            let scaleMult = islandEntry?.footprintWidth.map {
                $0 > 0 ? (plot.w + plot.d) / CGFloat($0) : 1
            } ?? 1
            if renderStyle == .voxel {
                drawVoxelCivicIsland(context: &context, plot: plot, floatZ: floatZ, waterfall: islandKey == "island.assembly")
                if let hitSink {
                    let top = floatZ + CivicArchetype.slabHeight
                    let box = CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d,
                                           z0: top - CityVoxelProps.islandDepth(for: plot), z1: top)
                    hitSink.record(CitySceneEntity(
                        sortKey: box.centroidKey, box: box, hitTarget: .civicIsland(plot.id), hitsProjectedBox: true
                    ))
                }
            } else if spriteAtlas.drawAnySprite(
                key: islandKey,
                context: &lifted,
                at: IsoProjection.project(midX, midY, 0),
                sample: sample,
                litFraction: max(0.15, bucket / 4.0),
                scaleMultiplier: scaleMult
            ), let hitSink {
                let box = CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z0: floatZ - 3.5, z1: floatZ)
                hitSink.record(CitySceneEntity(
                    sortKey: box.centroidKey, box: box,
                    projectedVisualBounds: spriteAtlas.projectedSpriteBounds(
                        key: islandKey, at: IsoProjection.project(midX, midY, floatZ), scaleMultiplier: scaleMult
                    ),
                    hitTarget: .civicIsland(plot.id)
                ))
            }
            drawCivicPlot(
                context: &lifted,
                plot: plot,
                sample: sample,
                lighting: lighting,
                band: band,
                wind: wind,
                floatZ: floatZ,
                cpuLoad: cpuLoad,
                hitSink: hitSink
            )
            return
        }
        if let hitSink {
            let box = CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z1: CivicArchetype.slabHeight)
            hitSink.record(CitySceneEntity(sortKey: box.centroidKey, box: box, hitTarget: .plot(plot.id), hitsProjectedBox: true))
        }
        drawPlotSlab(context: &context, plot: plot, sample: sample, lighting: lighting, band: band,
                     wind: wind, cpuLoad: cpuLoad, hitSink: hitSink)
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
        shadows: CitySurfaceShadows? = nil,
        wind: TreeWind? = nil,
        cpuLoad: Double = 0,
        hitSink: CitySceneHitSink? = nil
    ) {
        let hasPlazaTexture = !plot.isCivic && spriteAtlas.hasSprite(key: "ground.plaza")
        let pixelArtActive = renderStyle == .voxel || hasPlazaTexture || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0)
        let stoneSideBase = Self.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.road, 0.55)
        let slabZ = plot.isCivic ? CivicArchetype.slabHeight : CityScale.plotSlabHeight
        box(
            context: &context,
            x: plot.x,
            y: plot.y,
            w: plot.w,
            d: plot.d,
            h: slabZ,
            top: nightified(plot.isCivic ? DistrictStyle.Civic.plazaTop : CalmCityStyle.paper, sample: sample),
            se: nightified(pixelArtActive ? stoneSideBase : CalmCityStyle.road, sample: sample),
            sw: nightified(pixelArtActive ? stoneSideBase : CalmCityStyle.road, sample: sample, attenuation: 1.06)
        )
        let plazaTop = Self.surfacePath(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z: slabZ)
        if !plot.isCivic && (hasPlazaTexture || pixelArtActive) {
            if hasPlazaTexture {
                _ = spriteAtlas.drawTiledTexture(
                    key: "ground.plaza",
                    context: &context,
                    in: plazaTop,
                    sample: sample
                )
            } else {
                let settTop = Self.mixed(DistrictStyle.Civic.plazaTop, CalmCityStyle.paper, 0.35)
                context.fill(plazaTop, with: .color(nightified(settTop, sample: sample)))
                if band != .province {
                    var joints = Path()
                    let step: CGFloat = 3.2
                    let jointZ = slabZ + 0.005
                    var gx = plot.x + step
                    while gx < plot.x + plot.w - 0.5 {
                        joints.move(to: IsoProjection.project(gx, plot.y + 0.3, jointZ))
                        joints.addLine(to: IsoProjection.project(gx, plot.y + plot.d - 0.3, jointZ))
                        gx += step
                    }
                    var gy = plot.y + step
                    while gy < plot.y + plot.d - 0.5 {
                        joints.move(to: IsoProjection.project(plot.x + 0.3, gy, jointZ))
                        joints.addLine(to: IsoProjection.project(plot.x + plot.w - 0.3, gy, jointZ))
                        gy += step
                    }
                    context.stroke(joints, with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.065)), lineWidth: 0.45)
                }
            }
            context.stroke(plazaTop, with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.18)), lineWidth: 0.9)
        }
        if storm {
            let x = plot.x + plot.w, y = plot.y + plot.d
            let shade = Self.stormWash(night: sample.night)
            context.fill(plazaTop, with: .color(shade))
            fill(context: &context, [IsoProjection.project(x, plot.y), IsoProjection.project(x, y),
                                     IsoProjection.project(plot.x, y), IsoProjection.project(plot.x, y, slabZ),
                                     IsoProjection.project(x, y, slabZ), IsoProjection.project(x, plot.y, slabZ)], color: shade)
        }
        let x = plot.x + 0.25, y = plot.y + 0.25
        let farX = plot.x + plot.w - 0.25, farY = plot.y + plot.d - 0.25
        let trimZ = slabZ + 0.01
        stroke(context: &context, [IsoProjection.project(x, y, trimZ), IsoProjection.project(farX, y, trimZ),
                                   IsoProjection.project(farX, farY, trimZ), IsoProjection.project(x, farY, trimZ),
                                   IsoProjection.project(x, y, trimZ)],
               color: (hasPlazaTexture || pixelArtActive)
                ? nightified(CalmCityStyle.ink, sample: sample).opacity(0.18)
                : nightified(Self.mixed(CalmCityStyle.road, CalmCityStyle.paper, 0.4), sample: sample),
               width: 0.6)
        if plot.isCivic {
            drawCivicPlot(context: &context, plot: plot, sample: sample, lighting: lighting, band: band,
                          wind: wind, cpuLoad: cpuLoad, hitSink: hitSink)
            return
        }
        // Same pavilion set at every zoom band: culling to the tallest at
        // province made buildings visibly pop out of existence on zoom-out.
        // Density stages reveal extras beyond the baseline silhouette.
        let stage = densityStage(for: plot)
        let pavilions = visiblePavilions(for: plot)
        let casters = pavilions.prefix(CityRenderPolicies.shadowCasterCount(buildingCount: pavilions.count, band: band))
        var receiver = context
        receiver.clip(to: plazaTop)
        if let voxelFrame {
            voxelFrame.drawPools(context: &receiver, on: plot)
            shadows?.drawPodium(plot, in: &receiver)
            let caster = shadowPainter(lighting)
            for building in casters where shadows?.isRising(building, on: plot) != true {
                let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: stage)
                caster.drawVoxelPavilion(context: &receiver, plot: plot, building: building, pavilion: pavilion)
            }
            drawPlotGroundDecorations(context: &receiver, plot: plot, stage: stage, sample: sample, lighting: lighting, band: band)
            return
        }
        let hasHoistSprite = spriteAtlas.hasSprite(key: "prop.hoist")
        let hasAnimatedHoistSprite = spriteAtlas.hasSprite(key: "prop.hoist.anim")
        if band != .province, !hasPlazaTexture,
           pavilions.indices.contains(where: { buildingSpriteKey(for: plot, buildingIndex: $0) != nil }) {
            let fleckColor = nightified(CalmCityStyle.ink, sample: sample).opacity(0.055)
            let footprints = pavilions.map {
                CGRect(x: plot.x + $0.ox - 0.3, y: plot.y + $0.oy - 0.3, width: $0.bw + 0.6, height: $0.bd + 0.6)
            }
            var placed = 0
            for candidate in 0..<18 where placed < 5 {
                let hash = UInt(bitPattern: Self.byteHash("\(plot.id)-cobble-\(candidate)"))
                let fx = plot.x + 0.8 + CGFloat(hash % 991) / 991 * max(0.5, plot.w - 2.2)
                let fy = plot.y + 0.8 + CGFloat((hash >> 10) % 983) / 983 * max(0.5, plot.d - 2.2)
                guard !footprints.contains(where: { $0.contains(CGPoint(x: fx, y: fy)) }) else { continue }
                let cw: CGFloat = 0.42 + CGFloat((hash >> 20) % 5) * 0.06
                let cd: CGFloat = 0.34 + CGFloat((hash >> 23) % 4) * 0.05
                fill(
                    context: &context,
                    [
                        IsoProjection.project(fx, fy, trimZ),
                        IsoProjection.project(fx + cw, fy, trimZ),
                        IsoProjection.project(fx + cw, fy + cd, trimZ),
                        IsoProjection.project(fx, fy + cd, trimZ),
                    ],
                    color: fleckColor
                )
                placed += 1
            }
        }
        let visibleCompletePavilions = pavilions.filter { building in
            let tierCount = max(1, building.tiers.count)
            let visibleTiers = CityDensity.visibleTierCount(
                revealStage: building.revealStage,
                tierCount: tierCount,
                stage: stage
            )
            let complete = visibleTiers >= tierCount
            return complete || !(hasHoistSprite || hasAnimatedHoistSprite)
        }
        drawBuildingLightPools(
            context: &receiver,
            pavilions: visibleCompletePavilions,
            plot: plot,
            lighting: lighting,
            sample: sample,
            band: band
        )
        shadows?.drawPodium(plot, in: &receiver)
        for building in casters where shadows?.isRising(building, on: plot) != true {
            let tierCount = max(1, building.tiers.count)
            let visibleTiers = CityDensity.visibleTierCount(
                revealStage: building.revealStage,
                tierCount: tierCount,
                stage: stage
            )
            let complete = visibleTiers >= tierCount
            let fraction: CGFloat = complete || !building.tiers.indices.contains(visibleTiers - 1)
                ? 1 : building.tiers[visibleTiers - 1].f1
            let rect = CGRect(x: plot.x + building.ox, y: plot.y + building.oy, width: building.bw, height: building.bd)
            Self.boxShadow(in: &receiver, footprint: rect, height: min(building.h, Self.maxBuildingWorldHeight) * fraction,
                           z: slabZ, lighting: lighting)
        }
        drawPlotGroundDecorations(context: &receiver, plot: plot, stage: stage, sample: sample, lighting: lighting, band: band)
    }

    private func drawPlotGroundDecorations(
        context: inout GraphicsContext, plot: CityPlot, stage: Int, sample: CityPalette.Sample,
        lighting: CityLighting.Sample, band: ZoomBand
    ) {
        for tree in plot.trees where CityDensity.isRevealed(tree.revealStage, at: stage) {
            drawTreeShadow(context: &context, tree: tree, lighting: lighting, z: CityScale.plotSlabHeight)
        }
        drawPlotSlabDecorations(context: &context, plot: plot, sample: sample, band: band)
    }

    /// Flat painted podium dressing. Corner planters are resolved props
    /// (`CityPlacementResolver`) that paint through the depth scene.
    private func drawPlotSlabDecorations(
        context: inout GraphicsContext, plot: CityPlot, sample: CityPalette.Sample, band: ZoomBand
    ) {
        for decoration in CityRenderPolicies.plotSlabDecorations(style: renderStyle, band: band) {
            switch decoration {
            case .flowerDots: drawFlowerDots(context: &context, plot: plot, sample: sample)
            }
        }
    }

    /// One pavilion standing on its podium: pixel-art sprite, hoist, or
    /// the voxel tower with lid, crown, chimney, roof clutter, windows and
    /// operation dressing.
    func drawPlotBuilding(
        context parent: inout GraphicsContext,
        plot: CityPlot,
        building: BuildingSpec,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        wind: TreeWind? = nil
    ) {
        var context = parent
        let stage = densityStage(for: plot)
        if renderStyle == .voxel {
            let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: stage)
            drawVoxelPavilion(context: &context, plot: plot, building: building, pavilion: pavilion)
            if pavilion.complete {
                drawVoxelPavilionActivity(context: &context, plot: plot, building: building, pavilion: pavilion, sample: sample)
            }
            if let site = pavilion.scaffold, !voxelPavilionIsRising(plot: plot, building: building, date: wind?.date) {
                drawVoxelScaffold(context: &context, plot: plot, building: building, site: site)
            }
            return
        }
        let chimneyHost = visiblePavilions(for: plot).max(by: { $0.h < $1.h })
        let district = CityAtlasLayout.kind(for: plot.node)
        let hasHoistSprite = spriteAtlas.hasSprite(key: "prop.hoist")
        let hasAnimatedHoistSprite = spriteAtlas.hasSprite(key: "prop.hoist.anim")
        let state = CalmCityStyle.buildingState(for: plot)
        let tierCount = max(1, building.tiers.count)
        let visibleTiers = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tierCount, stage: stage)
        let complete = visibleTiers >= tierCount
        let sx = plot.x + building.ox, sy = plot.y + building.oy
        let buildingIndex = plot.buildings.firstIndex(of: building) ?? 0
        let spriteKey = buildingSpriteKey(for: plot, buildingIndex: buildingIndex)
        if complete, let spriteKey {
            let jobPressure = state == .allocated ? CityWindows.runningJobPressure(for: plot.node) : 0
            let litFraction = (state == .allocated && jobPressure > 0)
                ? max(0.25, 0.35 * jobPressure + 0.65 * CityWindows.occupancyFraction(jobPressure: jobPressure, t: sample.t))
                : 0
            let entry = spriteAtlas.entry(forKey: spriteKey)
            let scaleMult = entry?.footprintWidth.map { $0 > 0 ? (building.bw + building.bd) / CGFloat($0) : 1 } ?? 1
            let anchor = IsoProjection.project(sx + building.bw / 2, sy + building.bd / 2, CityScale.plotSlabHeight)
            if spriteAtlas.drawStaticSprite(
                key: spriteKey,
                context: &context,
                at: anchor,
                sample: sample,
                litFraction: litFraction,
                scaleMultiplier: scaleMult
            ) {
                return
            }
        } else if !complete, hasAnimatedHoistSprite {
            // Rendered in drawLiveOverlay via prop.hoist.anim.
            return
        } else if !complete, hasHoistSprite {
            let anchor = IsoProjection.project(sx + building.bw / 2, sy + building.bd / 2, CityScale.plotSlabHeight)
            let hoistScale = max(0.35, (building.bw + building.bd) / 10.0)
            if spriteAtlas.drawStaticSprite(
                key: "prop.hoist",
                context: &context,
                at: anchor,
                sample: sample,
                litFraction: 0.25,
                scaleMultiplier: hoistScale
            ) {
                return
            }
        }
        context.translateBy(x: 0, y: -CityScale.plotSlabHeight * IsoProjection.fz)
        let facade = state == .unknown
            ? Self.mixed(building.facade, RGB(r: 151, g: 158, b: 164), 0.88)
            : building.facade
        let base = CalmCityStyle.pavilionBase(facade: facade)
        var faces = CityPalette.faceColors(base: base, sample: sample, lighting: lighting, nightAttenuation: 0.92)
        let jobPressure = state == .allocated ? CityWindows.runningJobPressure(for: plot.node) : 0
        let occupancy = CityWindows.occupancyFraction(jobPressure: jobPressure, t: sample.t)
        faces.left = CityPalette.localLightLift(faces.left, lighting: lighting, utilization: occupancy)
        faces.right = CityPalette.localLightLift(faces.right, lighting: lighting, utilization: occupancy)
        if !complete {
            // A rising shell is wrapped in unbleached site sheeting, so
            // it reads as work in progress rather than a blank volume.
            let sheeting = Self.mixed(CalmCityStyle.paper, CalmCityStyle.soilDeep, 0.38)
            faces = CityPalette.faceColors(base: sheeting, sample: sample, lighting: lighting, nightAttenuation: 0.92)
        }
        let heightFraction: CGFloat = complete
            ? 1
            : building.tiers.indices.contains(visibleTiers - 1) ? building.tiers[visibleTiers - 1].f1 : 1
        let height = min(building.h, Self.maxBuildingWorldHeight) * heightFraction
        let crown = Self.crownHeight(for: building, tallest: chimneyHost, district: district)
        outlinedVoxelBox(
            context: &context,
            x: plot.x + building.ox,
            y: plot.y + building.oy,
            w: building.bw,
            d: building.bd,
            h: height,
            top: faces.top.color,
            se: faces.right.color,
            sw: faces.left.color,
            outlineWidth: 0.8,
            ink: outlineInk(sample)
        )
        // Tile cap: a slightly overhanging kawara-toned roof slab. Every
        // district shares the tile, so the skyline reads as one town.
        // Rising density buildings stay capless until their final tier
        // lands, so they read as under construction.
        if complete {
            let lidBase = CalmCityStyle.roofBase(wall: base)
            let lidFaces = CityPalette.faceColors(base: lidBase, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            let overhang: CGFloat = 0.22
            outlinedVoxelBox(
                context: &context,
                x: sx - overhang,
                y: sy - overhang,
                w: building.bw + overhang * 2,
                d: building.bd + overhang * 2,
                h: height + 0.5,
                z0: height,
                top: lidFaces.top.color,
                se: lidFaces.right.color,
                sw: lidFaces.left.color,
                outlineWidth: 0.8,
                ink: outlineInk(sample)
            )
            let lidZ = height + 0.5
            let near = IsoProjection.project(sx + building.bw + overhang, sy + building.bd + overhang, lidZ)
            let sunEdge = sample.diffuseLeft >= sample.diffuseRight
                ? IsoProjection.project(sx - overhang, sy + building.bd + overhang, lidZ)
                : IsoProjection.project(sx + building.bw + overhang, sy - overhang, lidZ)
            stroke(context: &context, [near, sunEdge], color: CalmCityStyle.paper.color.opacity(0.35 - 0.23 * sample.night), width: 0.6)
            if crown > 0 {
                outlinedVoxelBox(context: &context, x: sx + building.bw * 0.14, y: sy + building.bd * 0.14,
                                 w: building.bw * 0.72, d: building.bd * 0.72, h: lidZ + crown, z0: lidZ,
                                 top: lidFaces.top.color, se: lidFaces.right.color, sw: lidFaces.left.color, outlineWidth: 0.8, ink: outlineInk(sample))
            }
        } else if height > 0.6 {
            // Unfinished pavilion: an indigo site-cloth band under the
            // open top plus scaffold poles along the front face, so
            // settled mid-rise shells read as active construction sites
            // rather than capless boxes.
            let wrapBase = Self.mixed(CalmCityStyle.tile, CalmCityStyle.paper, 0.42)
            let wrapFaces = CityPalette.faceColors(base: wrapBase, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            outlinedVoxelBox(
                context: &context,
                x: sx - 0.05,
                y: sy - 0.05,
                w: building.bw + 0.1,
                d: building.bd + 0.1,
                h: height + 0.1,
                z0: height - min(0.55, height - 0.2),
                top: wrapFaces.top.color,
                se: wrapFaces.right.color,
                sw: wrapFaces.left.color,
                outlineWidth: 0.5,
                ink: outlineInk(sample)
            )
            // Bare frame: floor slabs ruled across both visible faces.
            var frame = Path()
            var slabZ: CGFloat = 1.5
            while slabZ < height - 0.75 {
                frame.move(to: IsoProjection.project(sx, sy + building.bd, slabZ))
                frame.addLine(to: IsoProjection.project(sx + building.bw, sy + building.bd, slabZ))
                frame.addLine(to: IsoProjection.project(sx + building.bw, sy, slabZ))
                slabZ += 1.5
            }
            context.stroke(frame, with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.42)), lineWidth: 0.35)
            let poleCount = max(2, Int(building.bw / 1.9))
            let woodTop = nightColor(150, 112, 70, sample: sample)
            let woodSe = nightColor(118, 86, 52, sample: sample)
            let woodSw = nightColor(100, 72, 44, sample: sample)
            for poleIndex in 0..<poleCount {
                let px = sx + 0.45 + CGFloat(poleIndex) * (building.bw - 0.9) / CGFloat(max(1, poleCount - 1))
                box(
                    context: &context,
                    x: px,
                    y: sy + building.bd + 0.18,
                    w: 0.09,
                    d: 0.09,
                    h: height + 0.5,
                    top: woodTop,
                    se: woodSe,
                    sw: woodSw
                )
            }
        }
        // Brick chimney on the plot's tallest pavilion: anchors the live
        // smoke puffs. Geometry-only (plot-id hash), so the retained base
        // stays byte-identical when jobs change.
        if complete, building == chimneyHost,
           UInt(bitPattern: Self.byteHash("\(plot.id)-smokes")) % 2 == 0 {
            let brick = Self.mixed(CalmCityStyle.coral, base, 0.35)
            let brickFaces = CityPalette.faceColors(base: brick, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            outlinedVoxelBox(
                context: &context,
                x: sx + building.bw * 0.28 - 0.35,
                y: sy + building.bd * 0.30 - 0.35,
                w: 0.7,
                d: 0.7,
                h: height + crown + 1.35,
                z0: height + crown + 0.4,
                top: brickFaces.top.color,
                se: brickFaces.right.color,
                sw: brickFaces.left.color,
                outlineWidth: 0.8,
                ink: outlineInk(sample)
            )
        }
        // Roof clutter: a hashed AC unit (and sometimes a slim vent) on
        // wider roofs breaks up the empty lid slabs. Geometry-only.
        let clutterHash = UInt(bitPattern: Self.byteHash("\(plot.id)-roof-\(building.ox)-\(building.oy)"))
        if complete, building.bw > 2.4, clutterHash % 4 != 0 {
            let grey = Self.mixed(CalmCityStyle.ink, CalmCityStyle.paper, 0.72)
            let greyFaces = CityPalette.faceColors(base: grey, sample: sample, lighting: lighting, nightAttenuation: 0.92)
            let inset: CGFloat = crown > 0 ? 0.14 : 0
            let roofW = building.bw * (1 - 2 * inset), roofD = building.bd * (1 - 2 * inset)
            let ux = sx + building.bw * inset + 0.15 + CGFloat(clutterHash % 61) / 61 * max(0, roofW - 1.8)
            let uy = sy + building.bd * inset + 0.15 + CGFloat((clutterHash >> 8) % 61) / 61 * max(0, roofD - 1.15)
            outlinedVoxelBox(
                context: &context,
                x: ux, y: uy, w: 0.85, d: 0.85,
                h: height + crown + 1.05, z0: height + crown + 0.5,
                top: greyFaces.top.color, se: greyFaces.right.color, sw: greyFaces.left.color,
                outlineWidth: 0.55,
                ink: outlineInk(sample)
            )
            if clutterHash % 3 == 0 {
                outlinedVoxelBox(
                    context: &context,
                    x: ux + 1.1, y: uy + 0.15, w: 0.4, d: 0.4,
                    h: height + crown + 1.45, z0: height + crown + 0.5,
                    top: greyFaces.top.color, se: greyFaces.right.color, sw: greyFaces.left.color,
                    outlineWidth: 0.55,
                    ink: outlineInk(sample)
                )
            }
        }
        if complete {
            drawPavilionWindows(context: &context, plot: plot, building: building, height: height, sample: sample)
            drawBuildingOperation(context: &context, plot: plot, x: sx, y: sy, w: building.bw, d: building.bd,
                                  height: height, floorZ: 0, sample: sample)
        }
    }

    private struct VoxelPavilion {
        let design: CityVoxelBuildings.Design
        let activity: CityVoxelBuildings.Activity
        let height: Int
        let complete: Bool
        /// Runtime-era layers painted on this pavilion: one of six cache keys.
        var era: CityRuntimeEra = .idle

        var scaffold: CityVoxelBuildings.Scaffold? {
            CityVoxelBuildings.scaffold(for: design, state: activity.state, height: height, complete: complete, era: era)
        }

        func key(plotID: String) -> String {
            "pavilion:\(plotID):\(design.slot):\(design.district.rawValue):\(design.w)x\(design.d)x\(height):\(design.facade):\(complete):\(activity.state.rawValue):\(activity.heat):\(activity.occupancy):\(activity.owner):e\(era.rawValue)"
        }

        func stack(building: BuildingSpec) -> CityVoxelStack {
            CityVoxelBuildings.stack(design: design, building: building, activity: activity, height: height,
                                     complete: complete, era: era)
        }
    }

    /// The plot's visible runtime era in the current voxel frame.
    func runtimeEra(for plot: CityPlot) -> CityRuntimeEra {
        voxelFrame?.runtimeEras[plot.id] ?? .idle
    }

    /// Era layers for one pavilion: host-only kickoff and crown layers.
    private func pavilionEra(for plot: CityPlot, building: BuildingSpec, complete: Bool) -> CityRuntimeEra {
        let era = runtimeEra(for: plot)
        guard complete, era != .idle else { return .idle }
        return CityVoxelBuildings.layerEra(era, host: building == eraHost(for: plot))
    }

    private func voxelPavilion(for plot: CityPlot, building: BuildingSpec, sample: CityPalette.Sample, stage: Int) -> VoxelPavilion {
        let slot = plot.buildings.firstIndex(of: building) ?? 0
        let design = CityVoxelBuildings.Design(plot: plot, building: building, slot: slot)
        let tiers = max(1, building.tiers.count)
        let visible = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tiers, stage: stage)
        let complete = visible >= tiers
        let fraction = !complete && building.tiers.indices.contains(visible - 1) ? building.tiers[visible - 1].f1 : 1
        let height = Int((CGFloat(design.height) * fraction).rounded())
        let mood = voxelFrame?.mood.nodesByPlotID[plot.id]
        let state = CalmCityStyle.buildingState(for: plot)
        let pavilionState = Self.voxelPavilionState(plot: plot, slot: slot, state: state)
        let allocated = state == .allocated
        let scheduler = allocated ? CityWindows.runningJobPressure(for: plot.node) : 0
        let utilization = allocated ? (mood?.utilization ?? max(0.16, scheduler)) : 0
        let heat = min(4, max(0, Int((utilization * 4).rounded())))
        let scheduledLights = CityWindows.occupancyFraction(jobPressure: max(scheduler, utilization), t: sample.t)
        let occupiedRooms = 0.17 + 0.61 * utilization + 0.22 * scheduledLights
        let occupancy = allocated ? max(1, min(4, Int((occupiedRooms * 4).rounded()))) : 0
        let ownsJob = mood?.hasOwnJob == true
        let owner = allocated && complete && ownsJob && building == completedChimneyHost(for: plot)
        let activity = CityVoxelBuildings.Activity(state: complete ? pavilionState : .building,
                                                   heat: complete ? heat : 0, occupancy: complete ? occupancy : 0, owner: owner)
        return VoxelPavilion(design: design, activity: activity, height: height, complete: complete,
                             era: pavilionEra(for: plot, building: building, complete: complete))
    }

    private static func voxelPavilionState(plot: CityPlot, slot: Int, state: CalmCityStyle.BuildingState) -> CityVoxelBuildings.State {
        switch state {
        case .allocated, .free:
            if slot == 0 && plot.node.jobs.contains(where: {
                $0.state == "CONFIGURING" || $0.state == "STARTING" || $0.state == "PENDING"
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
            design: .init(plot: plot, building: item.building, slot: plot.buildings.firstIndex(of: item.building) ?? 0),
            activity: .init(state: .building, heat: 0, occupancy: 0, owner: false),
            height: CityVoxelBuildings.units(level), complete: false
        )
    }

    private func voxelPavilionIsRising(plot: CityPlot, building: BuildingSpec, date: Date?) -> Bool {
        guard let date, let transition = voxelFrame?.construction[plot.id] else { return false }
        let rising = Self.constructionRising(plot: plot, transition: transition)
        guard let slot = rising.firstIndex(where: { $0.building == building }) else { return false }
        let progress = Self.constructionProgress(transition, at: date)
        return Self.constructionEase(progress: progress, slot: slot, count: rising.count) > 0.001
    }

    func voxelBuildingLights(for plot: CityPlot, building: BuildingSpec, sample: CityPalette.Sample, date: Date) -> [CityPixelLight] {
        let field = voxelFrame
        guard sample.night > 0.02 || field?.policy.scaffoldWorkLampsOn == true else { return [] }
        let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: densityStage(for: plot))
        var lights = pavilion.complete
            ? CityVoxelBuildings.lights(pavilion.design, building: building, activity: pavilion.activity,
                                       night: sample.night, era: pavilion.era)
            : []
        if let field, field.policy.scaffoldWorkLampsOn, let site = pavilion.scaffold,
           !voxelPavilionIsRising(plot: plot, building: building, date: date),
           let light = Self.scaffoldWorkLight(for: site, policy: field.policy) {
            lights.append(light)
        }
        return lights
    }

    func gatherRisingScaffoldLights(into field: CityVoxelFrame, plot: CityPlot, date: Date) {
        guard field.policy.scaffoldWorkLampsOn, let transition = field.construction[plot.id] else { return }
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
        let stage = densityStage(for: plot)
        let slot = plot.buildings.firstIndex(of: building) ?? 0
        let design = CityVoxelBuildings.Design(plot: plot, building: building, slot: slot)
        let tiers = max(1, building.tiers.count)
        let visible = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tiers, stage: stage)
        let complete = visible >= tiers
        let fraction = !complete && building.tiers.indices.contains(visible - 1) ? building.tiers[visible - 1].f1 : 1
        let height = Int((CGFloat(design.height) * fraction).rounded())
        let state = CalmCityStyle.buildingState(for: plot)
        let era = pavilionEra(for: plot, building: building, complete: complete)
        let activity = Self.voxelPavilionState(plot: plot, slot: slot, state: state)
        let scaffold = CityVoxelBuildings.scaffold(for: design, state: activity, height: height, complete: complete, era: era)
        return CityVoxelBuildings.visualBounds(at: CityVoxelBuildings.origin(plot: plot, building: building),
                                               design: design, building: building, height: height, complete: complete,
                                               scaffold: scaffold != nil, drained: state == .drained, era: era)
    }

    private func drawVoxelPavilion(context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec, pavilion: VoxelPavilion) {
        let anchor = CityVoxelBuildings.origin(plot: plot, building: building)
        drawVoxel(context: &context, key: pavilion.key(plotID: plot.id),
                  at: IsoProjection.project(anchor.x, anchor.y, shadowLighting == nil ? 0 : CityScale.plotSlabHeight),
                  lightCenter: IsoProjection.project(anchor.x + building.bw / 2, anchor.y + building.bd / 2)) {
            pavilion.stack(building: building)
        }
    }

    struct ScaffoldLift: Equatable {
        let deck: CGRect
        let top: CGFloat
        static let thickness = CityScale.world(8)

        var foot: CityWorldAnchor { CityWorldAnchor(x: deck.midX, y: deck.midY, z: top) }
    }

    struct ScaffoldWorkerPlacement: Equatable {
        let foot: CityWorldAnchor
        let seed: Int
        let onLift: Bool
    }

    nonisolated static func scaffoldLift(
        for site: CityVoxelBuildings.Scaffold, origin: CGPoint, time: TimeInterval, reduceMotion: Bool
    ) -> ScaffoldLift? {
        guard site.hasLift else { return nil }
        let phase = Double(site.design.seed % 251) / 251 * 2 * .pi
        let travel = reduceMotion ? 0.42 : 0.5 - 0.5 * cos(time * 1.4 + phase)
        let low = CityScale.humanHeightTexels + 12
        let rise = max(0, site.workDeckTop - low)
        let top = CityWhimsy.plotSlabHeight + CityScale.world(low) + CGFloat(travel) * CityScale.world(rise)
        return ScaffoldLift(
            deck: site.worldRect(origin: origin, site.liftX, site.deckY, site.liftWidth, CityScale.humanShoulderTexels),
            top: top
        )
    }

    nonisolated static func scaffoldWorkerPlacements(
        for site: CityVoxelBuildings.Scaffold?, origin: CGPoint, lift: ScaffoldLift?
    ) -> [ScaffoldWorkerPlacement] {
        guard let site else { return [] }
        let seed = Int(site.design.seed)
        let z = CityWhimsy.plotSlabHeight + CityScale.world(site.workDeckTop)
        func deckWorker(at fraction: Int, seed: Int) -> ScaffoldWorkerPlacement {
            let point = site.worldPoint(origin: origin, site.deckX + site.deckWidth * fraction / 100, site.workerY)
            return ScaffoldWorkerPlacement(foot: CityWorldAnchor(x: point.x, y: point.y, z: z), seed: seed, onLift: false)
        }
        let twoWorkers = seed & 1 == 0 && site.deckWidth >= 48
        var workers = [deckWorker(at: twoWorkers ? 27 : 50, seed: seed)]
        if twoWorkers { workers.append(deckWorker(at: 73, seed: seed + 7)) }
        if let lift { workers.append(ScaffoldWorkerPlacement(foot: lift.foot, seed: seed + 13, onLift: true)) }
        return workers
    }

    nonisolated static func scaffoldWorkLight(for site: CityVoxelBuildings.Scaffold, policy: CityWorldPolicy) -> CityPixelLight? {
        guard policy.scaffoldWorkLampsOn else { return nil }
        let p = site.lamp
        let point = site.localPoint(p.x, p.y + 1)
        let slab = CityScale.texels(CityWhimsy.plotSlabHeight)
        return CityPixelLight(position: SIMD3(Float(point.x), Float(point.y), Float(slab + p.z)),
                              color: 0xffbe73, radius: Float(CityScale.groundTexelsPerWorldUnit) * 1.65, intensity: 1.05)
    }

    private func drawVoxelScaffold(
        context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec, site: CityVoxelBuildings.Scaffold
    ) {
        guard shadowLighting == nil, let field = voxelFrame else { return }
        let origin = CityVoxelBuildings.origin(plot: plot, building: building)
        let lamp = site.lamp
        let lampZ = CityWhimsy.plotSlabHeight + CityScale.world(lamp.z)
        let point = site.worldPoint(origin: origin, lamp.x, lamp.y)
        let lampFoot = IsoProjection.project(point.x, point.y, lampZ)
        let lampAngle: Int = switch site.design.scaffoldFace {
        case .front: 0
        case .right: 12
        case .back: 8
        case .left: 4
        }
        let lit = field.policy.scaffoldWorkLampsOn
        drawVoxel(context: &context, key: lit ? "scaffold:lamp-lit" : "scaffold:lamp",
                  at: lampFoot, angle: lampAngle, surfaceZ: lampZ) {
            var stack = CityVoxelStack()
            stack.box(-3, -2, -3, 6, 3, 6, 0x53535b, material: .metal)
            stack.box(-2, 1, -2, 4, 1, 4, lit ? 0xffd18b : 0x9b8e75, material: .glass, emission: lit ? 255 : 0)
            return stack
        }

        let lift = Self.scaffoldLift(for: site, origin: origin,
                                     time: field.time, reduceMotion: reduceMotion)
        if let lift {
            box(context: &context, x: lift.deck.minX, y: lift.deck.minY, w: lift.deck.width, d: lift.deck.height,
                h: lift.top, z0: lift.top - ScaffoldLift.thickness,
                top: nightified(CalmCityStyle.marigold, sample: field.sample),
                se: nightified(CalmCityStyle.coral, sample: field.sample),
                sw: nightified(CalmCityStyle.soilDeep, sample: field.sample))
        }
        guard field.policy.scaffoldWorkersActive else { return }
        for worker in Self.scaffoldWorkerPlacements(for: site, origin: origin, lift: lift) {
            let foot = worker.foot
            let phase = Double(worker.seed % 19) / 19
            let pose = CityVoxelActors(role: .worker, state: .work, angle: site.design.scaffoldFace.alongX ? 0 : 4,
                                       seed: worker.seed, phase: phase,
                                       field: field, reduceMotion: reduceMotion)
            drawVoxel(context: &context, key: pose.key, at: IsoProjection.project(foot.x, foot.y, foot.z),
                      angle: pose.angle, surfaceZ: foot.z, build: pose.build)
        }
    }

    private func drawVoxelPavilionActivity(
        context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec, pavilion: VoxelPavilion, sample: CityPalette.Sample
    ) {
        let design = pavilion.design
        let activity = pavilion.activity
        let origin = CityVoxelBuildings.origin(plot: plot, building: building)
        let texels = CityVoxelBuildings.texels
        let pixel = IsoProjection.s / texels
        let seed = Double(design.seed % 251) / 251
        let time = reduceMotion ? 0 : voxelFrame?.time ?? 0
        let phase = time * (activity.state == .allocated ? 4.0 + Double(activity.heat) * 1.15 : 2.5) + seed * 11
        let lit = reduceMotion ? 0.72 : 0.48 + 0.44 * sin(phase)
        let sign = IsoProjection.project(
            origin.x + CGFloat(design.diodeX) / texels,
            origin.y + CGFloat(design.d + 10) / texels,
            CGFloat(design.diodeZ) / texels
        )
        let diode: Color? = switch activity.state {
        case .free: Color(red: 0.53, green: 0.94, blue: 0.69)
        case .allocated: Color(red: 1, green: 0.77 - Double(activity.heat) * 0.06, blue: 0.30)
        case .building: Color(red: 1, green: 0.79, blue: 0.36)
        case .drained: Color(red: 1, green: 0.43, blue: 0.29)
        case .unknown: nil
        }
        if let diode {
            context.fill(Path(CGRect(x: sign.x - 3 * pixel, y: sign.y - 2 * pixel, width: 6 * pixel, height: 4 * pixel)),
                         with: .color(diode.opacity(max(0.28, lit) * (0.82 + sample.night * 0.18))))
        }

        if activity.state == .allocated && design.coolerCount > 0 {
            let roof = design.top(building: building)
            for index in 0..<design.coolerCount {
                let cooler = design.cooler(on: roof, index: index)
                let lens = IsoProjection.project(origin.x + CGFloat(cooler.x + 7) / texels,
                                                 origin.y + CGFloat(cooler.y + 10) / texels,
                                                 CGFloat(cooler.z + 5) / texels)
                context.fill(Path(CGRect(x: lens.x - 2 * pixel, y: lens.y - pixel, width: 4 * pixel, height: 2 * pixel)),
                             with: .color(Color(red: 0.54, green: 1, blue: 0.78).opacity(lit)))
            }
        }

        guard activity.occupancy > 0, design.slot == 0 || activity.heat >= 3 else { return }
        let vent = design.chimney(on: design.top(building: building))
        let mouth = IsoProjection.project(origin.x + CGFloat(vent.x) / texels,
                                          origin.y + CGFloat(vent.y) / texels, CGFloat(vent.z) / texels)
        CityWeatherFX.drawChimneyExhaust(context: &context, at: mouth, time: time + 4 * seed,
                                       wind: voxelFrame?.mood.wind ?? 0, heat: activity.heat,
                                       sample: sample, reduceMotion: reduceMotion)
    }

    /// Emissive glazing bypasses diffuse wall shading; unlit glass follows the same palette night bucket.
    private struct CivicGlazing {
        let litCount: Int
        let warm: Color
        let cool: Color

        init(plot: CityPlot, sample: CityPalette.Sample) {
            // Integer ceil(n*b/4); adjacent measurements in the same bucket
            // must bake exactly the same glass and therefore the same image.
            litCount = (plot.civicArchetype.paneCount * (plot.cpuBucket ?? 0) + 3) / 4
            warm = CityRenderer.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.45 + 0.55 * sample.night).color
            cool = CityRenderer.mixed(DistrictStyle.Civic.glassDay, DistrictStyle.Civic.glassNight, sample.night).color
        }

        func pane(_ index: Int) -> Color { index < litCount ? warm : cool }
    }

    /// Work in lot-local xy and z above the plinth. The layout's solids are
    /// also the hit geometry and the anchors used by live machinery.
    private func drawCivicPlot(context: inout GraphicsContext, plot: CityPlot, sample: CityPalette.Sample,
                               lighting: CityLighting.Sample, band: ZoomBand, wind: TreeWind?,
                               floatZ: CGFloat = 0, cpuLoad: Double, hitSink: CitySceneHitSink?) {
        let type = plot.civicArchetype, halls = type.halls
        let glass = CivicGlazing(plot: plot, sample: sample)
        let state = CalmCityStyle.buildingState(for: plot)
        let onFloatingIsland = civicIslandSpriteKey(for: plot) != nil
        let voxel = renderStyle == .voxel
        let hallNudge: CGFloat = onFloatingIsland ? civicIslandHallNudge : 0
        let civicKey = voxel ? nil : spriteAtlas.firstAvailableKey([
            "building.civic.\(type.rawValue).\(state.rawValue)",
            "building.civic.\(type.rawValue)",
        ])
        var ctx = context
        let time = reduceMotion ? 0 : wind?.date.timeIntervalSinceReferenceDate ?? 0
        let slabZ = CivicArchetype.slabHeight + floatZ
        let dx = (plot.x - plot.y) * IsoProjection.s
        let dy = (plot.x + plot.y) * IsoProjection.fy
        let hitDY = dy - slabZ * IsoProjection.fz
        ctx.translateBy(x: dx, y: dy - CivicArchetype.slabHeight * IsoProjection.fz)

        // The island is painted as a composite (hall, trees, silo). Record
        // those pieces in its internal draw order, not as independent world
        // items that could separate and change that composition.
        func recordMass(_ mass: CivicMass, sprite: CGRect? = nil) {
            guard let hitSink else { return }
            let box = CityWorldBox(x: plot.x + mass.x, y: plot.y + mass.y, w: mass.w, d: mass.d, z0: slabZ, z1: slabZ + mass.roofH)
            hitSink.record(CitySceneEntity(
                sortKey: box.centroidKey, box: box, projectedVisualBounds: sprite?.offsetBy(dx: dx, dy: hitDY),
                hitTarget: onFloatingIsland ? .civicIsland(plot.id) : .plot(plot.id),
                hitsProjectedBox: sprite == nil
            ))
        }
        func shell(_ mass: CivicMass, flatLid: Bool) {
            recordMass(mass)
            civicBox(context: &ctx, x: mass.x, y: mass.y, w: mass.w, d: mass.d, bottom: 0, top: mass.h,
                     token: CalmCityStyle.pavilionBase(facade: mass.facade), sample: sample, lighting: lighting)
            if flatLid {
                civicBox(context: &ctx, x: mass.x, y: mass.y, w: mass.w, d: mass.d, bottom: mass.h, top: mass.roofH,
                         token: DistrictStyle.Civic.roofSlate, sample: sample, lighting: lighting)
            }
        }
        func operation(_ mass: CivicMass, main: Bool) {
            if state == .unknown || (state == .drained && main) {
                // The original repair decks / fog are authored with a 0.72wu
                // podium. Rebase that origin to this hall's plaza surface.
                var ops = ctx
                ops.translateBy(x: 0, y: 0.72 * IsoProjection.fz)
                drawBuildingOperation(context: &ops, plot: plot, x: mass.x, y: mass.y, w: mass.w, d: mass.d,
                                      height: mass.h + 0.72, floorZ: 0.72, sample: sample)
            } else {
                drawCivicDoor(context: &ctx, mass: mass, mode: plot.mode, sample: sample)
            }
        }
        func chimney(_ mass: CivicMass, from roof: CGFloat) {
            // The lower flue is inside the hall, not a brick overprint of the
            // roof. Only the portion protruding above the roof is visible.
            civicBox(context: &ctx, x: mass.x, y: mass.y, w: mass.w, d: mass.d, bottom: roof, top: mass.h - 0.2,
                     token: Self.mixed(DistrictStyle.Civic.clayBrick, CalmCityStyle.ink, 0.2), sample: sample, lighting: lighting)
            civicBox(context: &ctx, x: mass.x - 0.1, y: mass.y - 0.1, w: mass.w + 0.2, d: mass.d + 0.2,
                     bottom: mass.h - 0.2, top: mass.h, token: Self.mixed(CalmCityStyle.ink, CalmCityStyle.paper, 0.3),
                     sample: sample, lighting: lighting)
        }
        func localTree(_ tree: Tree, compact: Bool) -> Tree {
            Tree(
                x: compact ? plot.w * 0.5 + (tree.x - plot.x - plot.w * 0.5) * 0.62 : tree.x - plot.x,
                y: compact ? plot.d * 0.5 + (tree.y - plot.y - plot.d * 0.5) * 0.62 : tree.y - plot.y,
                size: compact ? tree.size * 0.85 : tree.size
            )
        }
        func tree(_ tree: Tree, formal: Bool, compact: Bool = false) {
            let local = localTree(tree, compact: compact)
            CitySpriteAtlas.withHeroLightOriginOffset(CGPoint(x: dx, y: dy), worldZ: slabZ) {
                drawTree(context: &ctx, tree: local, sample: sample, lollipop: formal, band: band, wind: wind)
            }
            if let hitSink {
                let rect = treeVisualBounds(local, band: band, lollipop: formal).offsetBy(dx: dx, dy: hitDY)
                let x = local.x + plot.x, y = local.y + plot.y
                let leafZ = (IsoProjection.project(x, y).y - rect.midY) / IsoProjection.fz
                let model = CityVoxelTree.model(for: local, lollipop: formal)
                let box = CityWorldBox.around(x: x, y: y, radius: model.trunkRadius(local),
                                             z0: slabZ, z1: slabZ + model.height(local))
                hitSink.record(CitySceneEntity(
                    sortKey: box.centroidKey, box: box, projectedVisualBounds: rect,
                    hitTarget: .tree(x: x, y: y, z: leafZ,
                                     bloomingCherry: Self.treeSpecies(for: local, lollipop: formal).blooming)
                ))
            }
        }
        let silo = type.silo
        let siloOffset = civicIslandSiloOffset(for: plot, islandKey: civicIslandSpriteKey(for: plot))
        let shiftedSilo = CivicMass(x: silo.x + siloOffset.dx, y: silo.y + siloOffset.dy,
                                    w: silo.w, d: silo.d, h: silo.h, roofH: silo.roofH, facade: silo.facade)
        var receiver = ctx
        receiver.clip(to: Self.surfacePath(x: 0, y: 0, w: plot.w, d: plot.d, z: 0))
        let compact = civicKey != nil && onFloatingIsland
        // The illustrated hall is smaller than its layout envelope. Match
        // the shadow to the atlas's actual foot, not the center of the lot.
        let layout = halls.reduce(CGRect.null) { $0.union($1.footprint) }
        let center = IsoProjection.project(layout.midX + hallNudge, layout.midY + hallNudge)
        let hallBounds = civicKey.flatMap { spriteAtlas.projectedSpriteBounds(key: $0, at: center) }
        let ratio = hallBounds.map { $0.width * 0.92 / (IsoProjection.s * (layout.width + layout.height)) } ?? 1
        let foot = hallBounds.map {
            IsoProjection.unproject(CGPoint(x: $0.midX, y: $0.maxY - 0.5 * ratio * (layout.width + layout.height) * IsoProjection.fy))
        } ?? (x: layout.midX, y: layout.midY)
        let siloKey = voxel ? nil : spriteAtlas.firstAvailableKey(["building.civic.silo.\(state.rawValue)", "building.civic.silo"])
        let siloCenter = IsoProjection.project(shiftedSilo.footprint.midX, shiftedSilo.footprint.midY)
        let siloRect = siloKey.flatMap { spriteAtlas.projectedSpriteBounds(key: $0, at: siloCenter) }
        if voxel {
            drawVoxelCivicHalls(context: &receiver, plot: plot, shadow: true)
            drawVoxelCivicSilo(context: &receiver, plot: plot, shadow: true)
        } else {
            for mass in halls {
                let rect = CGRect(x: foot.x + (mass.x - layout.midX) * ratio, y: foot.y + (mass.y - layout.midY) * ratio,
                                  width: mass.w * ratio, height: mass.d * ratio)
                Self.boxShadow(in: &receiver, footprint: rect, height: mass.roofH, lighting: lighting)
            }
            let siloFoot = siloRect.map { CGPoint(x: $0.midX, y: $0.maxY - $0.width * 0.20) } ?? siloCenter
            Self.roundShadow(in: &receiver, at: siloFoot, radius: (siloRect?.width ?? silo.w * IsoProjection.s) * 0.52 / IsoProjection.s,
                             height: silo.roofH, lighting: lighting)
        }
        for t in plot.trees where civicKey != nil || type == .courtyard || t.y >= plot.y + 12 {
            drawTreeShadow(context: &receiver, tree: localTree(t, compact: compact), lighting: lighting,
                           lollipop: t.y >= plot.y + 12)
        }
        if type == .courtyard {
            if renderStyle == .voxel {
                drawVoxelShadow(context: &receiver, key: CityRenderer.fountainShadowKey,
                                at: IsoProjection.project(Self.civicFountainCenter.x, Self.civicFountainCenter.y)) {
                    CityVoxelProps.fountain(frame: 0)
                }
            } else {
                Self.roundShadow(in: &receiver, at: IsoProjection.project(11, 10.6), radius: 1.2, height: 1.5, lighting: lighting)
            }
        }
        if renderStyle == .voxel, band == .street, type == .workshop {
            let rack = CityVoxelCivic.workshopRackSpot
            drawVoxelShadow(context: &receiver, key: "prop.server-rack", at: IsoProjection.project(rack.x, rack.y)) {
                CityVoxelProps.serverRack()
            }
        }
        var drewCivicSprite = false
        if let civicKey {
            let cpuBucket = plot.cpuBucket ?? 0
            let litFraction = (state == .allocated && cpuBucket > 0) ? max(0.25, Double(cpuBucket) / 4.0) : 0
            if spriteAtlas.drawStaticSprite(key: civicKey, context: &ctx, at: center, sample: sample, litFraction: litFraction) {
                if hitSink != nil, let rect = hallBounds {
                    let box = CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z0: slabZ, z1: slabZ + 14)
                    hitSink?.record(CitySceneEntity(
                        sortKey: box.centroidKey, box: box, projectedVisualBounds: rect.offsetBy(dx: dx, dy: hitDY),
                        hitTarget: onFloatingIsland ? .civicIsland(plot.id) : .plot(plot.id)
                    ))
                }
                if type == .courtyard {
                    drawCivicFountain(context: &ctx, sample: sample, band: band, time: time, heroOffset: CGPoint(x: dx, y: dy), slabZ: slabZ)
                }
                for t in plot.trees {
                    tree(t, formal: t.y >= plot.y + 12, compact: onFloatingIsland)
                }
                drewCivicSprite = true
            }
        }
        if voxel {
            CitySpriteAtlas.withHeroLightOriginOffset(CGPoint(x: dx, y: dy), worldZ: slabZ) {
                drawVoxelCivicHalls(context: &ctx, plot: plot, shadow: false)
            }
            halls.forEach { recordMass($0) }
            if type == .courtyard {
                drawCivicFountain(context: &ctx, sample: sample, band: band, time: time, heroOffset: CGPoint(x: dx, y: dy), slabZ: slabZ)
                for t in plot.trees where t.y < plot.y + 12 { tree(t, formal: false) }
            }
            for t in plot.trees where t.y >= plot.y + 12 { tree(t, formal: true) }
        } else if !drewCivicSprite {
            switch type {
            case .assembly:
                let hall = halls[0], annex = halls[1]
                shell(hall, flatLid: false)
                outlinedSawtoothRow(context: &ctx, x: hall.x, y: hall.y, w: hall.w, d: hall.d, baseH: hall.h,
                                    toothH: hall.roofH - hall.h, teeth: type.paneCount, glass: glass, sample: sample, lighting: lighting)
                if let stack = type.chimney {
                    let pitch = hall.w / CGFloat(type.paneCount)
                    let run = (stack.x + stack.w / 2 - hall.x).truncatingRemainder(dividingBy: pitch) / pitch
                    chimney(stack, from: hall.h + run * (hall.roofH - hall.h))
                }
                operation(hall, main: true)
                shell(annex, flatLid: true)
                for vent in Self.annexVents {
                    civicBox(context: &ctx, x: vent.x - 0.35, y: vent.y - 0.35, w: 0.7, d: 0.7, bottom: annex.roofH,
                             top: annex.roofH + 0.5, token: DistrictStyle.Civic.roofZinc, sample: sample, lighting: lighting)
                }
                operation(annex, main: false)

            case .workshop:
                // Shed one, linking passage, then shed two (nearer camera).
                for i in [0, 2, 1] {
                    let shed = halls[i]
                    shell(shed, flatLid: i == 2)
                    if i != 2 {
                        outlinedGablePrism(context: &ctx, x: shed.x, y: shed.y, w: shed.w, d: shed.d, eaveH: shed.h,
                                           ridgeH: shed.roofH, ridgeAxis: .vertical, facade: shed.facade, sample: sample, lighting: lighting)
                        drawWorkshopGlazing(context: &ctx, shed: shed, offset: i * 3, glass: glass, sample: sample)
                        if i == 1, let stack = type.chimney {
                            let fromRidge = abs(stack.x + stack.w / 2 - (shed.x + shed.w / 2)) / (shed.w / 2)
                            chimney(stack, from: shed.roofH - fromRidge * (shed.roofH - shed.h))
                        }
                    }
                    operation(shed, main: i == 0)
                }

            case .courtyard:
                let back = halls[0], left = halls[1], right = halls[2]
                shell(back, flatLid: true)
                civicBox(context: &ctx, x: 7, y: 3.4, w: 8, d: 1.8, bottom: 2.2, top: 2.9,
                         token: DistrictStyle.Civic.roofSlate, sample: sample, lighting: lighting)
                for i in 0..<3 {
                    let start = 7 + CGFloat(i) * 8 / 3
                    civicFace(context: &ctx, x: start + 0.07, y: 5.2, w: 8 / 3.0 - 0.14, bottom: 2.24, top: 2.85, color: glass.pane(i))
                }
                operation(back, main: true)
                shell(left, flatLid: true)
                operation(left, main: false)
                drawCivicFountain(context: &ctx, sample: sample, band: band, time: time, heroOffset: CGPoint(x: dx, y: dy), slabZ: slabZ)
                for t in plot.trees where t.y < plot.y + 12 { tree(t, formal: false) }
                shell(right, flatLid: true)
                operation(right, main: false)
            }
            for t in plot.trees where t.y >= plot.y + 12 { tree(t, formal: true) }
        }
        if renderStyle == .voxel, band == .street, type == .workshop {
            let rack = CityVoxelCivic.workshopRackSpot
            CitySpriteAtlas.withHeroLightOriginOffset(CGPoint(x: dx, y: dy), worldZ: slabZ) {
                drawWorkshopRack(context: &ctx, x: rack.x, y: rack.y, load: cpuLoad, time: time)
            }
        }
        if voxel {
            CitySpriteAtlas.withHeroLightOriginOffset(CGPoint(x: dx, y: dy), worldZ: slabZ) {
                drawVoxelCivicSilo(context: &ctx, plot: plot, shadow: false)
            }
            recordMass(shiftedSilo)
        } else if let siloKey {
            let memLit = Double(plot.memoryBucket ?? 0) / 4.0
            if spriteAtlas.drawStaticSprite(key: siloKey, context: &ctx, at: siloCenter, sample: sample, litFraction: memLit) {
                if hitSink != nil { recordMass(shiftedSilo, sprite: siloRect) }
            } else {
                drawCivicSilo(context: &ctx, silo: shiftedSilo, memoryBucket: plot.memoryBucket, sample: sample, lighting: lighting)
                recordMass(shiftedSilo)
            }
        } else {
            drawCivicSilo(context: &ctx, silo: shiftedSilo, memoryBucket: plot.memoryBucket, sample: sample, lighting: lighting)
            recordMass(shiftedSilo)
        }
        if !onFloatingIsland {
            drawPlotSlabDecorations(context: &context, plot: plot, sample: sample, band: band)
        }
    }

    private func drawCivicDoor(context: inout GraphicsContext, mass: CivicMass, mode: CityMode, sample: CityPalette.Sample) {
        let width = max(CityScale.minBuildingDoorWidth, min(1.6, mass.w * 0.3))
        let x = mass.x + (mass.w - width) / 2, y = mass.y + mass.d
        let h = max(CityScale.minBuildingDoorHeight, min(1.6, mass.h * 0.62))
        let trim = nightified(DistrictStyle.Civic.trimPaper, sample: sample)
        let ink = nightified(CalmCityStyle.ink, sample: sample)
        civicFace(context: &context, x: x - 0.15, y: y, w: width + 0.3, bottom: 0, top: h + 0.15, color: trim)
        civicFace(context: &context, x: x, y: y, w: width, bottom: 0, top: h,
                  color: mode == .vacant ? ink.opacity(0.55) : trim)
        if mode == .vacant {
            for direction: CGFloat in [-1, 1] {
                let hinge = direction < 0 ? x : x + width
                outlinedFacet(context: &context, [IsoProjection.project(hinge, y), IsoProjection.project(hinge + direction * 0.18, y + 0.6),
                                                  IsoProjection.project(hinge + direction * 0.18, y + 0.6, h), IsoProjection.project(hinge, y, h)],
                              color: trim, ink: outlineInk(sample))
            }
        } else {
            stroke(context: &context, [IsoProjection.project(x + width / 2, y), IsoProjection.project(x + width / 2, y, h)],
                   color: outlineInk(sample), width: 0.6)
            if mode == .lit {
                civicFace(context: &context, x: x + 0.08, y: y, w: width - 0.16, bottom: h * 0.73, top: h - 0.05,
                          color: CalmCityStyle.marigold.color)
            }
        }
    }

    /// Courtyard fountain centre in civic-plot local coordinates.
    static let civicFountainCenter = CGPoint(x: 11, y: 10.6)

    private func drawCivicFountain(context: inout GraphicsContext, sample: CityPalette.Sample, band: ZoomBand,
                                   time: TimeInterval, heroOffset: CGPoint, slabZ: CGFloat) {
        let center = Self.civicFountainCenter
        let anchor = IsoProjection.project(center.x, center.y)
        let light = sample.night > 0.2 ? 0.5 : 0
        if voxelFrame != nil {
            let frame = Self.fountainFrame(date: Date(timeIntervalSinceReferenceDate: time), speed: 1, phase: 0,
                                           reduceMotion: reduceMotion)
            CitySpriteAtlas.withHeroLightOriginOffset(heroOffset, worldZ: slabZ) {
                drawVoxelFountain(context: &context, at: anchor, surfaceZ: 0, frame: frame, sample: sample)
            }
            return
        }
        if renderStyle == .sprites {
            if band != .province,
               spriteAtlas.drawAnySprite(key: "prop.fountain.anim", context: &context, at: anchor,
                                         time: time, reduceMotion: reduceMotion, sample: sample, litFraction: light) {
                return
            }
            if spriteAtlas.drawStaticSprite(key: "prop.fountain", context: &context, at: anchor, sample: sample, litFraction: light) {
                return
            }
        }
        drawFountainBasin(context: &context, center: center, baseZ: 0, sample: sample, time: time)
    }

    func drawFountainBasin(context: inout GraphicsContext, center: CGPoint, baseZ: CGFloat,
                           sample: CityPalette.Sample, time: TimeInterval) {
        let x = center.x, y = center.y
        let fountain = CityScale.Prop.fountain
        let diameter = fountain.width
        let basin = Self.civicEllipse(x: x, y: y, z: baseZ + 0.10, width: diameter, height: diameter, vertical: false)
        let water = Self.civicEllipse(x: x, y: y, z: baseZ + 0.14, width: diameter * 0.8, height: diameter * 0.8, vertical: false)
        let foam = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.8), sample: sample, attenuation: 0.62)
        context.fill(basin, with: .color(nightified(DistrictStyle.Civic.limestone, sample: sample)))
        context.stroke(basin, with: .color(outlineInk(sample)), lineWidth: 0.7)
        context.fill(water, with: .color(nightified(CalmCityStyle.water, sample: sample)))
        let mouth = IsoProjection.project(x, y, baseZ + fountain.height * 0.54)
        stroke(context: &context, [IsoProjection.project(x, y, baseZ + 0.13), mouth],
               color: nightified(DistrictStyle.Civic.limestone, sample: sample), width: 1.1)
        var jets = Path(), spray = Path()
        for jet in 0..<3 {
            let angle = Double(jet) * 2 * .pi / 3
            let u = CGFloat(cos(angle)), v = CGFloat(sin(angle))
            let fall = IsoProjection.project(x + u * diameter * 0.28, y + v * diameter * 0.28, baseZ + 0.14)
            let arc = IsoProjection.project(x + u * diameter * 0.16, y + v * diameter * 0.16, baseZ + fountain.height)
            jets.move(to: mouth)
            jets.addQuadCurve(to: fall, control: arc)
            let pulse = time * 1.9 + Double(jet) / 3
            let t = CGFloat(reduceMotion ? 0.55 : pulse - floor(pulse))
            let p = 1 - t
            let dropX = p * p * mouth.x + 2 * p * t * arc.x + t * t * fall.x
            let dropY = p * p * mouth.y + 2 * p * t * arc.y + t * t * fall.y
            spray.addRect(CGRect(x: dropX - 0.39, y: dropY - 0.39, width: 0.78, height: 0.78))
        }
        context.stroke(jets, with: .color(foam.opacity(0.62)), lineWidth: 0.58)
        context.fill(spray, with: .color(foam))
    }

    private func drawWorkshopRack(context: inout GraphicsContext, x: CGFloat, y: CGFloat, load: Double, time: TimeInterval) {
        drawVoxel(context: &context, key: "prop.server-rack", at: IsoProjection.project(x, y)) {
            CityVoxelProps.serverRack()
        }
        let texels = CitySpriteAtlas.groundTexelsPerWorldUnit
        let pitch = IsoProjection.s / texels
        // LED coordinates share the rack's authored front face. Paint in the
        // civic composite so the lights ride the island without a new stamp.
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

    private func drawWorkshopGlazing(context: inout GraphicsContext, shed: CivicMass, offset: Int,
                                     glass: CivicGlazing, sample: CityPalette.Sample) {
        let ridge = shed.x + shed.w / 2
        let edgeZ = shed.roofH - 0.3 * (shed.roofH - shed.h) / (shed.w / 2)
        // Split the strip at the ridge so both halves follow the tile pitch.
        // Near (+y) panes project farther left on the screen.
        for i in 0..<3 {
            let y = shed.y + CGFloat(2 - i) * shed.d / 3 + 0.09, end = y + shed.d / 3 - 0.18
            let color = glass.pane(offset + i)
            for edge in [ridge - 0.3, ridge + 0.3] {
                fill(context: &context, [IsoProjection.project(edge, y, edgeZ), IsoProjection.project(ridge, y, shed.roofH),
                                         IsoProjection.project(ridge, end, shed.roofH), IsoProjection.project(edge, end, edgeZ)], color: color)
            }
        }
        let y = shed.y + shed.d
        let frame = Self.civicEllipse(x: ridge, y: y, z: 2.7, width: 1.2, height: 1.2, vertical: true)
        context.fill(frame, with: .color(nightified(DistrictStyle.Civic.trimPaper, sample: sample)))
        context.stroke(frame, with: .color(outlineInk(sample)), lineWidth: 0.8)
        context.fill(Self.civicEllipse(x: ridge, y: y, z: 2.7, width: 0.7, height: 0.7, vertical: true), with: .color(glass.cool))
    }

    private func drawCivicSilo(context: inout GraphicsContext, silo: CivicMass, memoryBucket: Int?,
                               sample: CityPalette.Sample, lighting: CityLighting.Sample) {
        let x = silo.x, y = silo.y, w = silo.w, d = silo.d, h = silo.h
        civicBox(context: &context, x: x, y: y, w: w, d: d, bottom: 0, top: h,
                 token: CalmCityStyle.pavilionBase(facade: silo.facade), sample: sample, lighting: lighting)
        let roof = CityPalette.faceColors(base: DistrictStyle.Civic.roofSlate, sample: sample, lighting: lighting)
        let a = IsoProjection.project(x, y, h), b = IsoProjection.project(x + w, y, h)
        let c = IsoProjection.project(x + w, y + d, h), e = IsoProjection.project(x, y + d, h)
        let peak = IsoProjection.project(x + w / 2, y + d / 2, silo.roofH)
        outlinedFacet(context: &context, [a, b, peak], color: roof.top.color, ink: outlineInk(sample))
        outlinedFacet(context: &context, [e, a, peak], color: roof.top.color, ink: outlineInk(sample))
        outlinedFacet(context: &context, [b, c, peak], color: roof.right.color, ink: outlineInk(sample))
        outlinedFacet(context: &context, [c, e, peak], color: roof.left.color, ink: outlineInk(sample))
        let bucket = memoryBucket ?? 0
        let level = 0.3 + (h - 0.6) * CGFloat(bucket) / 4
        if bucket < 4 {
            civicFace(context: &context, x: x + 0.18, y: y + d, w: w - 0.36, bottom: level, top: h - 0.3,
                      color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.18))
        }
        // Kiln is the civic district accent; its clay-brick facade is a separate token.
        if bucket > 0 {
            let token = bucket >= 3 ? CalmCityStyle.coral : Self.kiln
            civicFace(context: &context, x: x + 0.18, y: y + d, w: w - 0.36, bottom: 0.3, top: level,
                      color: nightified(token, sample: sample, attenuation: 0.6))
        }
    }

    private static let kiln = DistrictStyle.style(for: .civic).accent

    /// Operational state is painted with its host, not over nearer architecture.
    private func drawBuildingOperation(
        context: inout GraphicsContext,
        plot: CityPlot,
        x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat,
        height: CGFloat,
        floorZ: CGFloat,
        sample: CityPalette.Sample
    ) {
        let state = CalmCityStyle.buildingState(for: plot)
        let frontY = y + d + 0.06
        let ink = nightified(CalmCityStyle.ink, sample: sample, attenuation: 0.55)
        let trim = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.55)
        let steel = nightified(RGB(r: 113, g: 132, b: 141), sample: sample, attenuation: 0.6)
        let amber = nightified(CalmCityStyle.marigold, sample: sample, attenuation: 0.45)
        func facade(_ side: Bool, _ a: CGFloat, _ b: CGFloat, _ bottom: CGFloat, _ top: CGFloat) -> [CGPoint] {
            if side {
                return [
                    IsoProjection.project(x + w + 0.06, y + d * a, bottom),
                    IsoProjection.project(x + w + 0.06, y + d * b, bottom),
                    IsoProjection.project(x + w + 0.06, y + d * b, top),
                    IsoProjection.project(x + w + 0.06, y + d * a, top),
                ]
            }
            return [
                IsoProjection.project(x + w * a, frontY, bottom),
                IsoProjection.project(x + w * b, frontY, bottom),
                IsoProjection.project(x + w * b, frontY, top),
                IsoProjection.project(x + w * a, frontY, top),
            ]
        }
        let doorHeight = min(3.0, height * 0.36)
        let door = facade(false, 0.32, 0.68, floorZ, doorHeight)

        switch state {
        case .allocated, .free:
            // Broad workshop glazing reads at province scale; a quiet building
            // retains its intact glass and open entrance rather than looking ruined.
            for side in [false, true] {
                for row in 0..<2 {
                    let bottom = height * (0.40 + CGFloat(row) * 0.26)
                    let windows = facade(side, 0.14, 0.86, bottom, bottom + height * 0.14)
                    fill(context: &context, windows, color: ink)
                    let glass = state == .allocated
                        ? Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.10 + 0.52 * sample.night).color.opacity(0.9 + 0.08 * sample.night)
                        : nightified(CalmCityStyle.water, sample: sample, attenuation: 0.8).opacity(0.65)
                    fill(context: &context, facade(side, 0.17, 0.83, bottom + 0.13, bottom + height * 0.14 - 0.13), color: glass)
                    for column in 1..<4 {
                        let fraction = 0.14 + CGFloat(column) * 0.18
                        let mullion = side
                            ? [IsoProjection.project(x + w + 0.08, y + d * fraction, bottom), IsoProjection.project(x + w + 0.08, y + d * fraction, bottom + height * 0.14)]
                            : [IsoProjection.project(x + w * fraction, frontY + 0.02, bottom), IsoProjection.project(x + w * fraction, frontY + 0.02, bottom + height * 0.14)]
                        stroke(context: &context, mullion, color: ink, width: 0.8)
                    }
                }
            }
            fill(context: &context, door, color: ink)
            stroke(context: &context, door + [door[0]], color: trim, width: 1.2)
            if state == .free {
                // Two folded-back loading doors, leaving an unobstructed opening.
                for edge: CGFloat in [0.32, 0.68] {
                    let outward: CGFloat = edge < 0.5 ? -0.10 : 0.10
                    fill(context: &context, [
                        IsoProjection.project(x + w * edge, frontY, floorZ),
                        IsoProjection.project(x + w * (edge + outward), frontY + 0.55, floorZ),
                        IsoProjection.project(x + w * (edge + outward), frontY + 0.55, doorHeight),
                        IsoProjection.project(x + w * edge, frontY, doorHeight),
                    ], color: trim)
                }
            } else {
                fill(context: &context, facade(false, 0.36, 0.64, floorZ + 0.10, doorHeight - 0.15), color: CalmCityStyle.marigold.color.opacity(0.9))
                // Raised rooftop extractors give operating buildings a distinct
                // industrial silhouette even when individual windows are subpixel.
                for vent in 0..<3 {
                    let vx = x + w * (0.20 + CGFloat(vent) * 0.22)
                    outlinedVoxelBox(
                        context: &context, x: vx, y: y + d * 0.50,
                        w: w * 0.13, d: d * 0.22, h: height + 1.35, z0: height + 0.5,
                        top: trim, se: steel, sw: ink, outlineWidth: 0.7,
                        ink: outlineInk(sample)
                    )
                }
            }
        case .drained:
            // A repair site around an intact shell: real scaffold depth,
            // boarded access, working decks, and only a partial safety wrap.
            let timber = nightified(RGB(r: 181, g: 146, b: 98), sample: sample, attenuation: 0.58)
            let timberEdge = nightified(RGB(r: 116, g: 91, b: 66), sample: sample, attenuation: 0.58)
            let tube = nightified(RGB(r: 159, g: 174, b: 170), sample: sample, attenuation: 0.48)
            let net = nightified(RGB(r: 68, g: 115, b: 107), sample: sample, attenuation: 0.48)
            let outer: CGFloat = 0.95
            let levels = min(4, max(2, Int(height / 3.5)))
            let deckTop = height - 0.35
            func sitePoint(_ across: CGFloat, _ depth: CGFloat, _ z: CGFloat) -> CGPoint {
                IsoProjection.project(x + w * across, frontY + depth, z)
            }

            fill(context: &context, facade(false, 0.18, 0.82, floorZ + 0.03, height * 0.61), color: ink)
            fill(context: &context, facade(false, 0.21, 0.79, floorZ + 0.06, height * 0.59), color: steel)
            let firstSlatZ = floorZ + 0.08
            for slat in 1..<6 {
                let z = firstSlatZ + CGFloat(slat) * (height * 0.59 - firstSlatZ) / 6
                stroke(context: &context, [sitePoint(0.21, 0.02, z), sitePoint(0.79, 0.02, z)], color: ink.opacity(0.6), width: 0.55)
            }
            // Individual plywood sheets close a side opening without making
            // the intact shell look shattered or abandoned.
            fill(context: &context, facade(true, 0.26, 0.74, height * 0.34, height * 0.61), color: ink)
            fill(context: &context, facade(true, 0.29, 0.71, height * 0.35, height * 0.60), color: timber)
            for joint: CGFloat in [0.43, 0.57] {
                stroke(context: &context, [
                    IsoProjection.project(x + w + 0.09, y + d * joint, height * 0.35),
                    IsoProjection.project(x + w + 0.09, y + d * joint, height * 0.60),
                ], color: timberEdge, width: 0.55)
            }

            // Stacked roof timbers have gaps and a cross-laid upper layer;
            // a solid green rectangle here reads as a solar panel, not supplies.
            for sleeper in 0..<2 {
                outlinedVoxelBox(
                    context: &context, x: x + w * (0.17 + CGFloat(sleeper) * 0.30), y: y + d * 0.23,
                    w: w * 0.07, d: d * 0.34, h: height + 0.72, z0: height + 0.52,
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.4,
                    ink: outlineInk(sample)
                )
            }
            for plank in 0..<3 {
                outlinedVoxelBox(
                    context: &context, x: x + w * 0.12, y: y + d * (0.24 + CGFloat(plank) * 0.13),
                    w: w * 0.48, d: d * 0.09, h: height + 0.94, z0: height + 0.72,
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.4,
                    ink: outlineInk(sample)
                )
            }

            // The right bay is wrapped; the left stays open so platforms,
            // wall ties and the gap between scaffold and facade remain legible.
            fill(context: &context, [
                sitePoint(0.51, outer - 0.08, height * 0.29),
                sitePoint(0.91, outer - 0.08, height * 0.29),
                sitePoint(0.91, outer - 0.08, deckTop + 0.65),
                sitePoint(0.51, outer - 0.08, deckTop + 0.65),
            ], color: net.opacity(0.84))
            for seam in 1..<4 {
                let a = 0.51 + CGFloat(seam) * 0.10
                stroke(context: &context, [sitePoint(a, outer - 0.06, height * 0.29), sitePoint(a, outer - 0.06, deckTop + 0.65)], color: tube.opacity(0.23), width: 0.4)
            }
            // Rear uprights first; the front structure is drawn after decks.
            for a: CGFloat in [0.09, 0.50, 0.91] {
                stroke(context: &context, [sitePoint(a, 0.12, floorZ), sitePoint(a, 0.12, deckTop + 1.0)], color: steel, width: 0.85)
            }
            for level in 1...levels {
                let z = floorZ + CGFloat(level) * (deckTop - floorZ) / CGFloat(levels)
                let previous = floorZ + CGFloat(level - 1) * (deckTop - floorZ) / CGFloat(levels)
                // The deck casts a small contact shadow on its host wall.
                fill(context: &context, [
                    sitePoint(0.07, 0.01, z - 0.38), sitePoint(0.94, 0.01, z - 0.38),
                    sitePoint(0.94, 0.01, z), sitePoint(0.07, 0.01, z),
                ], color: ink.opacity(0.22))
                outlinedVoxelBox(
                    context: &context, x: x + w * 0.06, y: frontY + 0.08,
                    w: w * 0.89, d: outer + 0.12, h: z, z0: z - 0.16,
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.45,
                    ink: outlineInk(sample)
                )
                for a: CGFloat in [0.09, 0.50, 0.91] {
                    stroke(context: &context, [sitePoint(a, 0.12, z + 0.07), sitePoint(a, outer, z + 0.07)], color: tube, width: 0.65)
                }
                stroke(context: &context, [sitePoint(0.09, outer, z + 0.78), sitePoint(0.91, outer, z + 0.78)], color: tube, width: 0.85)
                // Alternating single diagonals keep the frame structural,
                // avoiding the repeated white-X lattice of the old treatment.
                let left: CGFloat = level.isMultiple(of: 2) ? 0.09 : 0.50
                let right: CGFloat = level.isMultiple(of: 2) ? 0.50 : 0.91
                stroke(context: &context, [sitePoint(left, outer, previous + 0.12), sitePoint(right, outer, z - 0.12)], color: steel, width: 0.8)
            }
            // A slightly raked access ladder occupies the unwrapped bay.
            let ladderFootZ = floorZ + 0.04
            for rail: CGFloat in [0.14, 0.26] {
                stroke(context: &context, [
                    sitePoint(rail, outer + 0.04, ladderFootZ),
                    sitePoint(rail + 0.06, outer + 0.04, deckTop + 0.35),
                ], color: tube, width: 0.95)
            }
            let rungs = min(12, max(4, Int(height / 1.2)))
            for rung in 1..<rungs {
                let fraction = CGFloat(rung) / CGFloat(rungs)
                let z = ladderFootZ + fraction * (deckTop + 0.35 - ladderFootZ)
                stroke(context: &context, [
                    sitePoint(0.14 + fraction * 0.06, outer + 0.05, z),
                    sitePoint(0.26 + fraction * 0.06, outer + 0.05, z),
                ], color: tube, width: 0.7)
            }
            for a: CGFloat in [0.09, 0.50, 0.91] {
                let px = x + w * a
                outlinedVoxelBox(
                    context: &context, x: px - 0.18, y: frontY + outer - 0.18,
                    w: 0.36, d: 0.36, h: floorZ + 0.15, z0: floorZ,
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.35,
                    ink: outlineInk(sample)
                )
                outlinedVoxelBox(
                    context: &context, x: px - 0.055, y: frontY + outer - 0.055,
                    w: 0.11, d: 0.11, h: deckTop + 1.0, z0: floorZ + 0.15,
                    top: tube, se: steel, sw: tube, outlineWidth: 0.3,
                    ink: outlineInk(sample)
                )
            }
            // A freestanding striped barrier blocks the shuttered entrance.
            let barrierY = outer + 0.22
            for a: CGFloat in [0.25, 0.75] {
                stroke(context: &context, [sitePoint(a, barrierY, floorZ), sitePoint(a, barrierY, floorZ + 1.4)], color: timberEdge, width: 1.5)
            }
            fill(context: &context, [
                sitePoint(0.20, barrierY, floorZ + 0.43), sitePoint(0.80, barrierY, floorZ + 0.43),
                sitePoint(0.80, barrierY, floorZ + 1.23), sitePoint(0.20, barrierY, floorZ + 1.23),
            ], color: amber)
            for stripe in 0..<5 {
                let a = 0.23 + CGFloat(stripe) * 0.10
                fill(context: &context, [
                    sitePoint(a, barrierY + 0.01, floorZ + 0.43), sitePoint(a + 0.045, barrierY + 0.01, floorZ + 0.43),
                    sitePoint(a + 0.10, barrierY + 0.01, floorZ + 1.23), sitePoint(a + 0.055, barrierY + 0.01, floorZ + 1.23),
                ], color: ink)
            }
        case .unknown:
            // Architectural detail recedes behind frosted faces and a low
            // roof-hugging veil. No invented damage or asserted occupation.
            let fog = RGB(r: 185, g: 199, b: 203)
            for side in [false, true] {
                var face = Path()
                face.addLines(facade(side, 0, 1, floorZ, height + 0.4))
                face.closeSubpath()
                context.fill(face, with: .linearGradient(
                    Gradient(colors: [
                        nightified(fog, sample: sample, attenuation: 0.35).opacity(0.86),
                        nightified(fog, sample: sample, attenuation: 0.5).opacity(0.40),
                    ]),
                    startPoint: IsoProjection.project(x + w / 2, frontY, height),
                    endPoint: IsoProjection.project(x + w / 2, frontY, floorZ)
                ))
            }
            fill(context: &context, [
                IsoProjection.project(x - 0.1, y - 0.1, height + 0.65),
                IsoProjection.project(x + w + 0.1, y - 0.1, height + 0.65),
                IsoProjection.project(x + w + 0.1, y + d + 0.1, height + 0.65),
                IsoProjection.project(x - 0.1, y + d + 0.1, height + 0.65),
            ], color: nightified(fog, sample: sample, attenuation: 0.35).opacity(0.85))
        }
    }



    /// A pinch of confetti flora on the plot apron. Positions hash from the
    /// stable plot id, so the retained base stays byte-identical when jobs
    /// change.
    private func drawFlowerDots(
        context: inout GraphicsContext,
        plot: CityPlot,
        sample: CityPalette.Sample
    ) {
        let tokens = [CalmCityStyle.coral, CalmCityStyle.marigold, CalmCityStyle.blossom]
        for index in 0..<6 {
            let hash = UInt(bitPattern: Self.byteHash("\(plot.id)-flower-\(index)"))
            let fx = plot.x + 0.8 + CGFloat(hash % 997) / 997 * (plot.w - 1.6)
            let fy = plot.y + plot.d - 0.55 - CGFloat((hash >> 10) % 97) / 97 * 0.5
            let p = IsoProjection.project(fx, fy, CityScale.plotSlabHeight + 0.04)
            let color = tokens[Int(hash % 3)]
            context.fill(
                Path(ellipseIn: CGRect(x: p.x - 0.8, y: p.y - 0.8, width: 1.6, height: 1.6)),
                with: .color(nightified(color, sample: sample, attenuation: 0.6))
            )
        }
    }

    /// Batched structural window cells whose warm subset follows deterministic
    /// GPU occupancy. The retained base key includes the occupancy signature.
    private func drawPavilionWindows(
        context: inout GraphicsContext,
        plot: CityPlot,
        building: BuildingSpec,
        height: CGFloat,
        sample: CityPalette.Sample
    ) {
        let rows = min(4, max(2, Int(height / 3.2)))
        let frontColumns = min(4, max(2, Int(building.bw / 1.8)))
        let sideColumns = min(3, max(1, Int(building.bd / 2.2)))
        let x = plot.x + building.ox, y = plot.y + building.oy
        let warm = Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.45 + 0.55 * sample.night)
        let cool = Self.mixed(CalmCityStyle.paper, CalmCityStyle.water, 0.45)
        let state = CalmCityStyle.buildingState(for: plot)
        let jobPressure = state == .allocated ? CityWindows.runningJobPressure(for: plot.node) : 0
        var warmCells = Path()
        var coolCells = Path()
        for row in 0..<rows {
            let wz = height - (CGFloat(row) + 0.7) * height / CGFloat(rows + 1)
            for column in 0..<frontColumns {
                let front = IsoProjection.project(x + (CGFloat(column) + 0.5) * building.bw / CGFloat(frontColumns), y + building.bd + 0.02, wz)
                let sequence = row * (frontColumns + sideColumns) + column
                let lit = state == .allocated && Self.pavilionWindowIsLit(
                    plotID: plot.id,
                    building: building,
                    sequence: sequence,
                    t: sample.t,
                    jobPressure: jobPressure
                )
                if lit {
                    Self.addFacadeCell(&warmCells, center: front, halfW: 0.72, halfH: 0.95, sideFace: false)
                } else {
                    Self.addFacadeCell(&coolCells, center: front, halfW: 0.72, halfH: 0.95, sideFace: false)
                }
            }
            for column in 0..<sideColumns {
                let side = IsoProjection.project(x + building.bw + 0.02, y + (CGFloat(column) + 0.5) * building.bd / CGFloat(sideColumns), wz)
                let sequence = row * (frontColumns + sideColumns) + frontColumns + column
                if state == .allocated && Self.pavilionWindowIsLit(
                    plotID: plot.id,
                    building: building,
                    sequence: sequence,
                    t: sample.t,
                    jobPressure: jobPressure
                ) {
                    Self.addFacadeCell(&warmCells, center: side, halfW: 0.72, halfH: 0.95, sideFace: true)
                } else {
                    Self.addFacadeCell(&coolCells, center: side, halfW: 0.72, halfH: 0.95, sideFace: true)
                }
            }
        }
        context.fill(warmCells, with: .color(warm.color.opacity(0.95)))
        context.fill(coolCells, with: .color(nightified(cool, sample: sample, attenuation: 0.6).opacity(state == .unknown ? 0.15 : 0.55)))
    }

    private func drawBuildingLightPools(
        context: inout GraphicsContext,
        pavilions: [BuildingSpec],
        plot: CityPlot,
        lighting: CityLighting.Sample,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
        guard band != .province, plot.mode == .lit || plot.mode == .half else { return }
        let detailScale = band == .street ? 1.0 : 0.65
        let occupancy = CityWindows.occupancyFraction(
            jobPressure: CityWindows.runningJobPressure(for: plot.node),
            t: sample.t
        )
        let opacity = CityLighting.windowPoolOpacity(
            for: lighting,
            utilization: occupancy,
            detailScale: detailScale
        )
        guard opacity > 0.01 else { return }

        for (index, building) in pavilions.enumerated() where plot.mode == .lit || index == 0 {
            let center = IsoProjection.project(
                plot.x + building.ox + building.bw * 0.5,
                plot.y + building.oy + building.bd + 0.55,
                CityScale.plotSlabHeight + 0.02
            )
            let radius = max(4, min(10, (building.bw + building.bd) * 0.65))
            fillSoftRadialEllipse(
                context: &context,
                center: center,
                radiusX: radius,
                radiusY: radius * 0.38,
                color: Color(red: 1, green: 0.64, blue: 0.28).opacity(opacity)
            )
        }
    }

    func civicBox(context: inout GraphicsContext, x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat,
                          bottom: CGFloat, top: CGFloat, token: RGB, sample: CityPalette.Sample, lighting: CityLighting.Sample) {
        let faces = CityPalette.faceColors(base: token, sample: sample, lighting: lighting)
        outlinedVoxelBox(context: &context, x: x, y: y, w: w, d: d, h: top, z0: bottom,
                         top: faces.top.color, se: faces.right.color, sw: faces.left.color, outlineWidth: 0.8, ink: outlineInk(sample))
    }

    private func civicFace(context: inout GraphicsContext, x: CGFloat, y: CGFloat, w: CGFloat,
                           bottom: CGFloat, top: CGFloat, color: Color) {
        fill(context: &context, [IsoProjection.project(x, y, bottom), IsoProjection.project(x + w, y, bottom),
                                 IsoProjection.project(x + w, y, top), IsoProjection.project(x, y, top)], color: color)
    }

    /// Circle/ellipse in a real architectural plane, not a screen-space oval.
    private static func civicEllipse(x: CGFloat, y: CGFloat, z: CGFloat, width: CGFloat, height: CGFloat, vertical: Bool) -> Path {
        let p = IsoProjection.project(x, y, z)
        let transform = CGAffineTransform(a: IsoProjection.s, b: IsoProjection.fy,
                                          c: vertical ? 0 : -IsoProjection.s, d: vertical ? -IsoProjection.fz : IsoProjection.fy,
                                          tx: p.x, ty: p.y)
        return Path(ellipseIn: CGRect(x: -width / 2, y: -height / 2, width: width, height: height)).applying(transform)
    }

    private func outlinedGablePrism(context: inout GraphicsContext, x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat,
                                    eaveH: CGFloat, ridgeH: CGFloat, ridgeAxis: Axis, facade: RGB,
                                    sample: CityPalette.Sample, lighting: CityLighting.Sample) {
        let alongY = ridgeAxis == .vertical
        let span = alongY ? w : d, run = alongY ? d : w
        func p(_ across: CGFloat, _ along: CGFloat, _ h: CGFloat) -> CGPoint {
            IsoProjection.project(x + (alongY ? across : along), y + (alongY ? along : across), h)
        }
        let ridge0 = p(span / 2, 0, ridgeH), ridge1 = p(span / 2, run, ridgeH)
        let nearL = p(0, run, eaveH), nearR = p(span, run, eaveH)
        let roof = CityPalette.faceColors(base: DistrictStyle.Civic.roofTile, sample: sample, lighting: lighting)
        let wall = CityPalette.faceColors(base: CalmCityStyle.pavilionBase(facade: facade), sample: sample, lighting: lighting)
        outlinedFacet(context: &context, [p(0, 0, eaveH), ridge0, ridge1, nearL], color: roof.top.color, ink: outlineInk(sample))
        outlinedFacet(context: &context, [nearL, nearR, ridge1], color: (alongY ? wall.left : wall.right).color, ink: outlineInk(sample))
        outlinedFacet(context: &context, [ridge0, p(span, 0, eaveH), nearR, ridge1], color: (alongY ? roof.right : roof.left).color, ink: outlineInk(sample))
    }

    private func outlinedSawtoothRow(context: inout GraphicsContext, x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat,
                                     baseH: CGFloat, toothH: CGFloat, teeth: Int, glass: CivicGlazing,
                                     sample: CityPalette.Sample, lighting: CityLighting.Sample) {
        let pitch = w / CGFloat(teeth), high = baseH + toothH, front = y + d
        let zinc = CityPalette.faceColors(base: DistrictStyle.Civic.roofZinc, sample: sample, lighting: lighting)
        let slate = CityPalette.faceColors(base: DistrictStyle.Civic.roofSlate, sample: sample, lighting: lighting)
        for i in 0..<teeth {
            let start = x + CGFloat(i) * pitch, end = start + pitch
            let low = IsoProjection.project(start, front, baseH), peak = IsoProjection.project(end, front, high)
            let sill = IsoProjection.project(end, front, baseH), ridge = IsoProjection.project(end, y, high)
            outlinedFacet(context: &context, [IsoProjection.project(start, y, baseH), ridge, peak, low], color: zinc.top.color, ink: outlineInk(sample))
            outlinedFacet(context: &context, [ridge, IsoProjection.project(end, y, baseH), sill, peak], color: slate.right.color, ink: outlineInk(sample))
            outlinedFacet(context: &context, [low, sill, peak], color: slate.left.color, ink: outlineInk(sample))
            let paneEnd = end - 0.14
            fill(context: &context, [IsoProjection.project(start + 0.50, front, baseH + 0.12),
                                     IsoProjection.project(paneEnd, front, baseH + 0.12),
                                     IsoProjection.project(paneEnd, front, baseH + 1.02)],
                 color: glass.pane(i))
        }
    }

    /// Appends a parallelogram lying in a building facade plane: `sideFace` selects the
    /// x-constant (northeast/southeast-right) face shear; otherwise the y-constant front face.
    static func addFacadeCell(_ path: inout Path, center p: CGPoint, halfW: CGFloat, halfH: CGFloat, sideFace: Bool) {
        let shear = halfW * IsoProjection.fy / IsoProjection.s * (sideFace ? -1 : 1)
        path.move(to: CGPoint(x: p.x - halfW, y: p.y - shear - halfH))
        path.addLine(to: CGPoint(x: p.x + halfW, y: p.y + shear - halfH))
        path.addLine(to: CGPoint(x: p.x + halfW, y: p.y + shear + halfH))
        path.addLine(to: CGPoint(x: p.x - halfW, y: p.y - shear + halfH))
        path.closeSubpath()
    }
}

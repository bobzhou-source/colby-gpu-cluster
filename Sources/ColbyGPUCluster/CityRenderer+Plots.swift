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
        let stage = densityStage(for: plot)
        return visiblePavilions(for: plot).filter {
            let tiers = max(1, $0.tiers.count)
            return CityDensity.visibleTierCount(revealStage: $0.revealStage, tierCount: tiers, stage: stage) >= tiers
        }.max { $0.h < $1.h }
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
        speedMultiplier: Double = 1.0
    ) {
        let raw = date.timeIntervalSince(transition.start) / CityWorldSimulation.densityTransitionDuration
        let progress = CGFloat(min(max(raw, 0), 1))
        let rising = Self.constructionRising(plot: plot, transition: transition)
        if getenv("CITY_CONSTRUCT_DEBUG") != nil {
            FileHandle.standardError.write("construct-debug plot=\(plot.id) buildings=\(plot.buildings.count) rising=\(rising.count) from=\(transition.fromStage) to=\(transition.toStage)\n".data(using: .utf8)!)
        }
        guard !rising.isEmpty else { return }
        if band != .province {
            for item in rising {
                drawConstructionTape(context: &context, plot: plot, building: item.building, sample: sample, band: band)
            }
            drawConstructionCrew(context: &context, plot: plot, rising: rising, layer: .behindShells, date: date, sample: sample)
        }
        for (slot, item) in rising.enumerated() {
            // Staggered rise: earlier slots break ground first, everyone
            // lands together by the end of the transition window.
            let delay = rising.count > 1 ? 0.4 * CGFloat(slot) / CGFloat(rising.count - 1) : 0
            let local = min(max((progress - delay) / max(0.001, 1 - delay), 0), 1)
            let eased = local * local * (3 - 2 * local)
            let lift = reduceMotion ? item.to : item.from + (item.to - item.from) * eased
            guard lift > 0.01 else { continue }
            if renderStyle == .voxel {
                // Stage the site in a few discrete lifts, not a new raster for
                // every display tick. The launch/descent of the crew stays live.
                guard eased > 0.001 else { continue }
                let step = reduceMotion ? 8 : min(8, max(1, Int((eased * 8).rounded(.up))))
                let level = item.from + (item.to - item.from) * CGFloat(step) / 8
                let atTarget = step == 8 && eased >= 0.995
                let target = atTarget ? voxelPavilion(for: plot, building: item.building, sample: sample, stage: transition.toStage) : nil
                let pavilion = target ?? VoxelPavilion(
                    design: CityVoxelBuildings.Design(plot: plot, building: item.building,
                                                     slot: plot.buildings.firstIndex(of: item.building) ?? 0),
                    activity: .init(state: .building, heat: 0, occupancy: 0, owner: false),
                    height: CityVoxelBuildings.units(level), complete: false
                )
                var layer = context
                if reduceMotion { layer.opacity = Double(eased) }
                drawVoxelPavilion(context: &layer, plot: plot, building: item.building, pavilion: pavilion)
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
                    outlineWidth: 0.8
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
                        outlineWidth: 0.5
                    )
                }
            }
            var layer = context
            if reduceMotion {
                // Reduced motion swaps the vertical rise for a quiet fade-in.
                layer.opacity = Double(eased)
            }
            drawShell(&layer)
        }
        if band != .province {
            drawConstructionCrew(context: &context, plot: plot, rising: rising, layer: .inFrontOfShells, date: date, sample: sample)
            drawConstructionSiteProps(context: &context, plot: plot, rising: rising, date: date, sample: sample, speedMultiplier: speedMultiplier)
            if let craneKey = spriteAtlas.firstAvailableKey(["prop.crane"]),
               let first = rising.first {
                let b = first.building
                let cx = plot.x + b.ox + b.bw + 0.9
                let cy = plot.y + b.oy + 0.4
                let cranePt = IsoProjection.project(cx, cy, renderStyle == .voxel ? 0.7 : 0)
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
                    top: coneCoral, se: coneCoral.opacity(0.75), sw: coneCoral.opacity(0.58), ink: Self.outlineInk
                )
                drawOutlinedVoxelBox(
                    context: &ctx, at: conePoint, w: 0.22, d: 0.22, h: 0.09, z0: 0.10,
                    top: coneStripe, se: coneStripe.opacity(0.78), sw: coneStripe.opacity(0.6), ink: Self.outlineInk
                )
                drawOutlinedVoxelBox(
                    context: &ctx, at: conePoint, w: 0.12, d: 0.12, h: 0.11, z0: 0.19,
                    top: coneCoral, se: coneCoral.opacity(0.78), sw: coneCoral.opacity(0.6), ink: Self.outlineInk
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


    /// Which side of the rising shells a crew member draws on, so workers
    /// pass behind the shell on the far lap and in front on the near lap.
    private enum CrewLayer {
        case behindShells
        case inFrontOfShells
    }

    /// Hard-hat crew working the rising shells: a walker laps the tape line
    /// while a second hammers the south face with dust puffs. All motion is
    /// deterministic from `date` alone.
    private func drawConstructionCrew(
        context: inout GraphicsContext,
        plot: CityPlot,
        rising: [(building: BuildingSpec, from: CGFloat, to: CGFloat)],
        layer: CrewLayer,
        date: Date,
        sample: CityPalette.Sample
    ) {
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        var workerSlots = 0
        for (buildingIndex, item) in rising.enumerated() where workerSlots < 3 {
            let building = item.building
            let bx = plot.x + building.ox
            let by = plot.y + building.oy
            // Walkers lap the tape line, which stands pad 1.2 off the walls.
            let pad: CGFloat = 1.2
            let perimeter = 2 * (building.bw + 2 * pad) + 2 * (building.bd + 2 * pad)
            guard perimeter > 0.01 else { continue }
            let lapDistance = CGFloat((time * 0.9 + Double(buildingIndex) * 2.3).truncatingRemainder(dividingBy: Double(perimeter)))
            let walker = perimeterPoint(
                x: bx - pad,
                y: by - pad,
                w: building.bw + 2 * pad,
                d: building.bd + 2 * pad,
                distance: lapDistance
            )
            let walkerInFront = walker.y > by + building.bd / 2
            if walkerInFront == (layer == .inFrontOfShells) {
                let wp = IsoProjection.project(walker.x, walker.y, 0.05)
                drawWorkerBlob(
                    context: &context,
                    at: wp,
                    key: "\(plot.id)-crew-\(buildingIndex)",
                    heading: walker.heading,
                    date: date,
                    sample: sample
                )
            }
            workerSlots += 1
            // Hammerer on the first rising shell: bouncing strikes at the
            // south face plus a cycling dust puff at the strike point.
            if buildingIndex == 0, workerSlots < 3, layer == .inFrontOfShells {
                let hx = bx + building.bw / 2
                let hy = by + building.bd + 0.62
                let strike = reduceMotion ? 0 : abs(sin(time * 7.0)) * 0.14
                let hp = IsoProjection.project(hx, hy, 0.05 + strike)
                drawWorkerBlob(
                    context: &context,
                    at: hp,
                    key: "\(plot.id)-hammer",
                    heading: CGSize(width: 0, height: -1),
                    date: date,
                    sample: sample
                )
                workerSlots += 1
                if !reduceMotion {
                    let age = CGFloat((time + 0.35).truncatingRemainder(dividingBy: 0.9) / 0.9)
                    let puffCenter = IsoProjection.project(hx, by + building.bd - 0.05, 0.25)
                    let radius = 0.25 + age * 0.85
                    let puffRect = CGRect(x: puffCenter.x - radius, y: puffCenter.y - radius * 0.72, width: radius * 2, height: radius * 1.44)
                    let puffColor = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.18).opacity(Double(1 - age) * 0.4)
                    context.fill(Path(ellipseIn: puffRect), with: .color(puffColor))
                }
            }
        }
    }

    /// Maps a distance along a rectangle's perimeter to a world point and
    /// travel heading; used by the lapping construction walker.
    private func perimeterPoint(x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, distance: CGFloat) -> (x: CGFloat, y: CGFloat, heading: CGSize) {
        let perimeter = 2 * w + 2 * d
        var s = distance.truncatingRemainder(dividingBy: perimeter)
        if s < 0 { s += perimeter }
        if s < w { return (x + s, y, CGSize(width: 1, height: 0)) }
        s -= w
        if s < d { return (x + w, y + s, CGSize(width: 0, height: 1)) }
        s -= d
        if s < w { return (x + w - s, y + d, CGSize(width: -1, height: 0)) }
        s -= w
        return (x, y + d - s, CGSize(width: 0, height: -1))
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
        let px = plot.x + b.ox + b.bw + 0.95
        let py = plot.y + b.oy + b.bd * 0.35
        if renderStyle == .voxel {
            let contact = IsoProjection.project(min(px, plot.x + plot.w - 0.6), py, CityVoxelBuildings.foundationZ)
            drawVoxel(context: &context, key: "prop.loading-pallet", at: contact, shadow: false) {
                CityVoxelProps.loadingPallet()
            }
            return
        }
        if let hoistKey = spriteAtlas.firstAvailableKey(["prop.hoist.anim", "prop.hoist"]) {
            let hoistPt = IsoProjection.project(px, py, 0)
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
        let ink = Self.outlineInk
        let drawStack: (inout GraphicsContext) -> Void = { ctx in
            drawOutlinedVoxelBox(
                context: &ctx, at: IsoProjection.project(px, py, 0.02), w: 0.9, d: 0.7, h: 0.09, z0: 0,
                top: wood, se: wood.opacity(0.75), sw: wood.opacity(0.58), ink: ink
            )
            drawOutlinedVoxelBox(
                context: &ctx, at: IsoProjection.project(px, py, 0.02), w: 0.5, d: 0.42, h: 0.34, z0: 0.09,
                top: crate, se: crate.opacity(0.78), sw: crate.opacity(0.6), ink: ink
            )
            drawOutlinedVoxelBox(
                context: &ctx, at: IsoProjection.project(px + 0.1, py - 0.06, 0.02), w: 0.34, d: 0.3, h: 0.26, z0: 0.43,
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
        key: String,
        heading: CGSize,
        date: Date,
        sample: CityPalette.Sample
    ) {
        if voxelFrame != nil {
            let projected = CGSize(width: (heading.width - heading.height) * IsoProjection.s,
                                   height: (heading.width + heading.height) * IsoProjection.fy)
            drawBlob(context: &context, at: point, key: key, heading: projected, date: date,
                     sample: sample, role: .agent, action: .work)
            return
        }
        if let workerKey = spriteAtlas.firstAvailableKey(["actor.worker.work"]) {
            context.fill(
                Path(ellipseIn: CGRect(x: point.x - 0.27, y: point.y - 0.10, width: 0.54, height: 0.20)),
                with: .color(.black.opacity(0.30))
            )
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
        let ink = Self.outlineInk
        let skin = Color(red: 0.99, green: 0.80, blue: 0.62)
        var figureContext = context
        if CityRenderPolicies.shouldMirrorBlob(heading: heading) {
            figureContext.concatenate(CGAffineTransform(translationX: point.x, y: 0).scaledBy(x: -1, y: 1).translatedBy(x: -point.x, y: 0))
        }
        figureContext.fill(
            Path(ellipseIn: CGRect(x: point.x - 0.27, y: point.y - 0.10, width: 0.54, height: 0.20)),
            with: .color(.black.opacity(0.30))
        )
        let bodyHeight = Self.humanWorldHeight * 0.625 * heightScale
        let headHeight = Self.humanWorldHeight * 0.375 * heightScale
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: 0.28, d: 0.24, h: bodyHeight, z0: 0,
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

    /// Plot podium: the 0.7wu slab with its plaza surface, cobble flecks,
    /// building ground shadows, light pools, tree shadows, flowers and
    /// corner planters. Buildings and trees stand on it as separate items.
    func drawPlotSlab(
        context: inout GraphicsContext,
        plot: CityPlot,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        band: ZoomBand,
        wind: TreeWind? = nil,
        cpuLoad: Double = 0,
        hitSink: CitySceneHitSink? = nil
    ) {
        let hasPlazaTexture = !plot.isCivic && spriteAtlas.hasSprite(key: "ground.plaza")
        let pixelArtActive = renderStyle == .voxel || hasPlazaTexture || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0)
        let stoneSideBase = Self.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.road, 0.55)
        box(
            context: &context,
            x: plot.x,
            y: plot.y,
            w: plot.w,
            d: plot.d,
            h: 0.7,
            top: nightified(plot.isCivic ? DistrictStyle.Civic.plazaTop : CalmCityStyle.paper, sample: sample),
            se: nightified(pixelArtActive ? stoneSideBase : CalmCityStyle.road, sample: sample),
            sw: nightified(pixelArtActive ? stoneSideBase : CalmCityStyle.road, sample: sample, attenuation: 1.06)
        )
        if !plot.isCivic && (hasPlazaTexture || pixelArtActive) {
            var plazaTop = Path()
            plazaTop.addLines([
                IsoProjection.project(plot.x, plot.y, 0.7),
                IsoProjection.project(plot.x + plot.w, plot.y, 0.7),
                IsoProjection.project(plot.x + plot.w, plot.y + plot.d, 0.7),
                IsoProjection.project(plot.x, plot.y + plot.d, 0.7),
            ])
            plazaTop.closeSubpath()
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
                    var gx = plot.x + step
                    while gx < plot.x + plot.w - 0.5 {
                        joints.move(to: IsoProjection.project(gx, plot.y + 0.3, 0.705))
                        joints.addLine(to: IsoProjection.project(gx, plot.y + plot.d - 0.3, 0.705))
                        gx += step
                    }
                    var gy = plot.y + step
                    while gy < plot.y + plot.d - 0.5 {
                        joints.move(to: IsoProjection.project(plot.x + 0.3, gy, 0.705))
                        joints.addLine(to: IsoProjection.project(plot.x + plot.w - 0.3, gy, 0.705))
                        gy += step
                    }
                    context.stroke(joints, with: .color(CalmCityStyle.ink.color.opacity(0.065)), lineWidth: 0.45)
                }
            }
            if let field = voxelFrame, field.storm {
                context.fill(plazaTop, with: .color(stormShade(field)))
            }
            context.stroke(plazaTop, with: .color(CalmCityStyle.ink.color.opacity(0.18)), lineWidth: 0.9)
        }
        let x = plot.x + 0.25, y = plot.y + 0.25
        let farX = plot.x + plot.w - 0.25, farY = plot.y + plot.d - 0.25
        stroke(context: &context, [IsoProjection.project(x, y, 0.71), IsoProjection.project(farX, y, 0.71),
                                   IsoProjection.project(farX, farY, 0.71), IsoProjection.project(x, farY, 0.71),
                                   IsoProjection.project(x, y, 0.71)],
               color: (hasPlazaTexture || pixelArtActive)
                ? CalmCityStyle.ink.color.opacity(0.18)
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
        if renderStyle == .voxel {
            let count = CityRenderPolicies.shadowCasterCount(buildingCount: pavilions.count, band: band)
            let contactZ = CityVoxelBuildings.foundationZ
            // The stack is authored from street datum so point lights and
            // shadows share its pivot. Rebase the ground shadow onto the pad.
            let shadowHeightFraction = contactZ / 10
            let shadowX = lighting.shadowOffset.width * shadowHeightFraction
            let shadowY = lighting.shadowOffset.height * shadowHeightFraction
            for building in pavilions.prefix(count) {
                let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: stage)
                let anchor = CityVoxelBuildings.origin(plot: plot, building: building)
                drawVoxelShadow(context: &context, key: pavilion.key(plotID: plot.id),
                                at: IsoProjection.project(anchor.x - shadowX, anchor.y - shadowY, contactZ)) {
                    pavilion.stack(building: building)
                }
            }
            voxelFrame?.drawPools(context: &context, on: plot)
            drawPlotGroundDecorations(context: &context, plot: plot, stage: stage, sample: sample, lighting: lighting, band: band)
            return
        }
        let hasHoistSprite = spriteAtlas.hasSprite(key: "prop.hoist")
        let hasAnimatedHoistSprite = spriteAtlas.hasSprite(key: "prop.hoist.anim")
        if band != .province, !hasPlazaTexture,
           pavilions.indices.contains(where: { buildingSpriteKey(for: plot, buildingIndex: $0) != nil }) {
            let fleckColor = CalmCityStyle.ink.color.opacity(0.055)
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
                        IsoProjection.project(fx, fy, 0.71),
                        IsoProjection.project(fx + cw, fy, 0.71),
                        IsoProjection.project(fx + cw, fy + cd, 0.71),
                        IsoProjection.project(fx, fy + cd, 0.71),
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
        for building in visibleCompletePavilions {
            let x = plot.x + building.ox, y = plot.y + building.oy, w = building.bw, d = building.bd
            fill(context: &context, [IsoProjection.project(x + w, y, 0.71), IsoProjection.project(x + w + 0.6, y, 0.71),
                                     IsoProjection.project(x + w + 0.6, y + d + 0.6, 0.71), IsoProjection.project(x, y + d + 0.6, 0.71),
                                     IsoProjection.project(x, y + d, 0.71), IsoProjection.project(x + w, y + d, 0.71)],
                 color: CalmCityStyle.ink.color.opacity(0.10 * (1 - 0.5 * sample.night)))
        }
        drawBuildingLightPools(
            context: &context,
            pavilions: visibleCompletePavilions,
            plot: plot,
            lighting: lighting,
            sample: sample,
            band: band
        )
        let shadowCasterCount = CityRenderPolicies.shadowCasterCount(
            buildingCount: pavilions.count,
            band: band
        )
        for building in pavilions.prefix(shadowCasterCount) {
            let tierCount = max(1, building.tiers.count)
            let visibleTiers = CityDensity.visibleTierCount(
                revealStage: building.revealStage,
                tierCount: tierCount,
                stage: stage
            )
            let complete = visibleTiers >= tierCount
            let buildingIndex = plot.buildings.firstIndex(of: building) ?? 0
            let hasBuildingSprite = complete && buildingSpriteKey(for: plot, buildingIndex: buildingIndex) != nil
            let hoistReplacement = !complete && (hasHoistSprite || hasAnimatedHoistSprite)
            if hoistReplacement { continue }
            let fraction: CGFloat = complete
                ? 1
                : building.tiers.indices.contains(visibleTiers - 1) ? building.tiers[visibleTiers - 1].f1 : 1
            if let shadow = Self.realtimeShadowQuad(
                x: plot.x + building.ox,
                y: plot.y + building.oy,
                bw: building.bw,
                bd: building.bd,
                h: min(building.h, Self.maxBuildingWorldHeight) * fraction,
                lighting: lighting,
                offsetScale: hasBuildingSprite ? 0.42 : 1.0
            ) {
                fill(
                    context: &context,
                    shadow,
                    color: CalmCityStyle.ink.color.opacity(lighting.shadowOpacity * (hasBuildingSprite ? 0.50 : 1.0))
                )
            }
        }
        drawPlotGroundDecorations(context: &context, plot: plot, stage: stage, sample: sample, lighting: lighting, band: band)
    }

    private func drawPlotGroundDecorations(
        context: inout GraphicsContext, plot: CityPlot, stage: Int, sample: CityPalette.Sample,
        lighting: CityLighting.Sample, band: ZoomBand
    ) {
        for tree in plot.trees where CityDensity.isRevealed(tree.revealStage, at: stage) {
            drawTreeShadow(context: &context, tree: tree, sample: sample, z: voxelFrame == nil ? 0.02 : 0.7)
        }
        if band != .province {
            drawFlowerDots(context: &context, plot: plot, sample: sample)
            drawCornerPlanters(context: &context, plot: plot, sample: sample, lighting: lighting)
        }
    }

    /// One pavilion standing on its podium: pixel-art sprite, hoist, or
    /// the voxel tower with lid, crown, chimney, roof clutter, windows and
    /// operation dressing.
    func drawPlotBuilding(
        context: inout GraphicsContext,
        plot: CityPlot,
        building: BuildingSpec,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample,
        wind: TreeWind? = nil
    ) {
        let stage = densityStage(for: plot)
        if renderStyle == .voxel {
            let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: stage)
            drawVoxelPavilion(context: &context, plot: plot, building: building, pavilion: pavilion)
            if pavilion.complete {
                drawVoxelPavilionActivity(context: &context, plot: plot, building: building, pavilion: pavilion, sample: sample)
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
            let anchor = IsoProjection.project(sx + building.bw / 2, sy + building.bd / 2, 0)
            if let entry {
                drawSpriteContactSeam(
                    context: &context,
                    at: anchor,
                    entry: entry,
                    scaleMultiplier: scaleMult,
                    opacity: 0.28
                )
            }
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
            let anchor = IsoProjection.project(sx + building.bw / 2, sy + building.bd / 2, 0)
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
            outlineWidth: 0.8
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
                outlineWidth: 0.8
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
                                 top: lidFaces.top.color, se: lidFaces.right.color, sw: lidFaces.left.color, outlineWidth: 0.8)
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
                outlineWidth: 0.5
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
                outlineWidth: 0.8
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
                outlineWidth: 0.55
            )
            if clutterHash % 3 == 0 {
                outlinedVoxelBox(
                    context: &context,
                    x: ux + 1.1, y: uy + 0.15, w: 0.4, d: 0.4,
                    h: height + crown + 1.45, z0: height + crown + 0.5,
                    top: greyFaces.top.color, se: greyFaces.right.color, sw: greyFaces.left.color,
                    outlineWidth: 0.55
                )
            }
        }
        if complete {
            drawPavilionWindows(context: &context, plot: plot, building: building, height: height, sample: sample)
            drawBuildingOperation(context: &context, plot: plot, x: sx, y: sy, w: building.bw, d: building.bd, height: height, sample: sample)
        }
    }

    private struct VoxelPavilion {
        let design: CityVoxelBuildings.Design
        let activity: CityVoxelBuildings.Activity
        let height: Int
        let complete: Bool
        /// Runtime-era layers painted on this pavilion: one of six cache keys.
        var era: CityRuntimeEra = .idle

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
        let starting = voxelPavilionIsStarting(plot: plot, slot: slot, state: state)
        let pavilionState: CityVoxelBuildings.State = switch state {
        case .allocated: starting ? .building : .allocated
        case .free: starting ? .building : .free
        case .drained: .drained
        case .unknown: .unknown
        }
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

    private func voxelPavilionIsStarting(plot: CityPlot, slot: Int, state: CalmCityStyle.BuildingState) -> Bool {
        slot == 0 && (state == .allocated || state == .free) && plot.node.jobs.contains {
            $0.state == "CONFIGURING" || $0.state == "STARTING" || $0.state == "PENDING"
        }
    }

    func voxelBuildingLights(for plot: CityPlot, building: BuildingSpec, sample: CityPalette.Sample) -> [CityPixelLight] {
        guard sample.night > 0.02 else { return [] }
        let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: densityStage(for: plot))
        guard pavilion.complete else { return [] }
        return CityVoxelBuildings.lights(pavilion.design, building: building, activity: pavilion.activity,
                                         night: sample.night, era: pavilion.era)
    }

    func voxelBuildingVisualBounds(plot: CityPlot, building: BuildingSpec) -> CGRect {
        let stage = densityStage(for: plot)
        let tiers = max(1, building.tiers.count)
        let visible = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tiers, stage: stage)
        let complete = visible >= tiers
        let fraction = !complete && building.tiers.indices.contains(visible - 1) ? building.tiers[visible - 1].f1 : 1
        let slot = plot.buildings.firstIndex(of: building) ?? 0
        let design = CityVoxelBuildings.Design(plot: plot, building: building, slot: slot)
        let height = Int((CGFloat(design.height) * fraction).rounded())
        let state = CalmCityStyle.buildingState(for: plot)
        let scaffold = !complete || (state == .drained && slot == 0) || voxelPavilionIsStarting(plot: plot, slot: slot, state: state)
        return CityVoxelBuildings.visualBounds(at: CityVoxelBuildings.origin(plot: plot, building: building),
                                               design: design, building: building, height: height, complete: complete,
                                               scaffold: scaffold, drained: state == .drained,
                                               era: pavilionEra(for: plot, building: building, complete: complete))
    }

    private func drawVoxelPavilion(context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec, pavilion: VoxelPavilion) {
        let anchor = CityVoxelBuildings.origin(plot: plot, building: building)
        drawVoxel(context: &context, key: pavilion.key(plotID: plot.id),
                  at: IsoProjection.project(anchor.x, anchor.y), shadow: false,
                  lightCenter: IsoProjection.project(anchor.x + building.bw / 2, anchor.y + building.bd / 2)) {
            pavilion.stack(building: building)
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
        if activity.state == .building {
            // A small work lift rides the outer scaffold on assigned jobs
            // that have not yet started. Unassigned queue jobs stay in traffic.
            let x = origin.x + CGFloat(design.w * 3 / 4) / texels
            let y = origin.y + CGFloat(design.d + 12) / texels
            let travel = reduceMotion ? 0.42 : 0.5 - 0.5 * cos(time * 1.4 + seed * 6.28)
            let floor = CityVoxelBuildings.foundationZ + 0.48 + CGFloat(travel) * CGFloat(pavilion.height) / texels * 0.5
            box(context: &context, x: x, y: y, w: 0.38, d: 0.30, h: floor + 0.22, z0: floor,
                top: nightified(CalmCityStyle.marigold, sample: sample),
                se: nightified(CalmCityStyle.coral, sample: sample),
                sw: nightified(CalmCityStyle.soilDeep, sample: sample))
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
        let exhaust = Color(red: 0.88 - 0.38 * sample.night, green: 0.86 - 0.32 * sample.night, blue: 0.81 - 0.18 * sample.night)
        let count = reduceMotion ? 1 : 2 + activity.heat / 2
        for puff in 0..<count {
            let offset = time * (0.26 + Double(activity.heat) * 0.05) + Double(puff) / Double(count) + seed
            let age = reduceMotion ? 0.32 : offset - floor(offset)
            let x = mouth.x + CGFloat((age * age * 16).rounded()) * pixel
            let y = mouth.y - CGFloat((age * 42 + 2).rounded()) * pixel
            let radius = CGFloat(3 + Int(age * 10)) * pixel
            var shape = Path()
            shape.addRect(CGRect(x: x - radius, y: y - radius * 0.50, width: radius * 2, height: radius))
            shape.addRect(CGRect(x: x - radius * 0.58, y: y - radius * 0.78, width: radius * 1.16, height: radius * 1.56))
            context.fill(shape, with: .color(exhaust.opacity((1 - age) * (0.36 + Double(activity.heat) * 0.10))))
        }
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

    private func drawSpriteContactSeam(
        context: inout GraphicsContext,
        at anchor: CGPoint,
        entry: CitySpriteAtlas.SpriteEntry,
        scaleMultiplier: CGFloat = 1,
        opacity: Double
    ) {
        let wPt = CGFloat(entry.worldWidth ?? 9.5) * IsoProjection.s * scaleMultiplier
        let aspect = CGFloat(entry.pixelHeight ?? 280) / CGFloat(max(1, entry.pixelWidth ?? 240))
        let hPt = wPt * aspect
        let ay = CGFloat(entry.anchorY ?? 0.85)
        let bottomY = anchor.y + (1 - ay) * hPt + 0.7
        let halfW = wPt * 0.49
        let halfH = halfW * (IsoProjection.fy / IsoProjection.s)
        fill(
            context: &context,
            [
                CGPoint(x: anchor.x, y: bottomY - halfH * 2),
                CGPoint(x: anchor.x + halfW, y: bottomY - halfH),
                CGPoint(x: anchor.x, y: bottomY),
                CGPoint(x: anchor.x - halfW, y: bottomY - halfH),
            ],
            color: CalmCityStyle.ink.color.opacity(opacity)
        )
    }

    private func drawCivicHallContactSeam(
        context: inout GraphicsContext,
        type: CivicArchetype,
        halls: [CivicMass],
        center: CGPoint,
        entry: CitySpriteAtlas.SpriteEntry,
        opacity: Double
    ) {
        guard type == .workshop, halls.count >= 2 else {
            drawSpriteContactSeam(context: &context, at: center, entry: entry, opacity: opacity)
            return
        }
        let wPt = CGFloat(entry.worldWidth ?? 14.8) * IsoProjection.s
        let aspect = CGFloat(entry.pixelHeight ?? 269) / CGFloat(max(1, entry.pixelWidth ?? 320))
        let hPt = wPt * aspect
        let ay = CGFloat(entry.anchorY ?? 0.8)
        let bottomY = center.y + (1 - ay) * hPt + 0.7
        // Workshop has two parallel wings with an open front courtyard notch.
        for (dxFrac, dyFrac, wFrac) in [(-0.22, -0.05, 0.25), (0.14, 0.0, 0.34)] as [(CGFloat, CGFloat, CGFloat)] {
            let cx = center.x + wPt * dxFrac
            let by = bottomY + hPt * dyFrac
            let halfW = wPt * wFrac
            let halfH = halfW * (IsoProjection.fy / IsoProjection.s)
            fill(
                context: &context,
                [
                    CGPoint(x: cx, y: by - halfH * 2),
                    CGPoint(x: cx + halfW, y: by - halfH),
                    CGPoint(x: cx, y: by),
                    CGPoint(x: cx - halfW, y: by - halfH),
                ],
                color: CalmCityStyle.ink.color.opacity(opacity)
            )
        }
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
        let hallNudge: CGFloat = onFloatingIsland ? -0.8 : 0
        let civicKey = spriteAtlas.firstAvailableKey([
            "building.civic.\(type.rawValue).\(state.rawValue)",
            "building.civic.\(type.rawValue)",
        ])
        if civicKey != nil && onFloatingIsland {
            let minX = halls.map(\.x).min() ?? 0
            let maxX = halls.map { $0.x + $0.w }.max() ?? 22
            let minY = halls.map(\.y).min() ?? 0
            let maxY = halls.map { $0.y + $0.d }.max() ?? 16
            let midX = (minX + maxX) / 2
            let midY = (minY + maxY) / 2
            let spanWorld = (maxX - minX) + (maxY - minY)
            let spriteWorld = CGFloat(spriteAtlas.entry(forKey: civicKey ?? "")?.worldWidth ?? 14.8)
            let footprintScale = spanWorld > 0 ? min(1.0, (spriteWorld / spanWorld) * 0.92) : 0.56
            for mass in halls {
                let sw = mass.w * footprintScale
                let sd = mass.d * footprintScale
                let sx = midX + (mass.x - midX) * footprintScale + hallNudge
                let sy = midY + (mass.y - midY) * footprintScale + hallNudge
                if let shadow = Self.realtimeShadowQuad(
                    x: plot.x + sx,
                    y: plot.y + sy,
                    bw: sw,
                    bd: sd,
                    h: mass.roofH,
                    lighting: lighting,
                    offsetScale: 0.38
                ) {
                    fill(context: &context, shadow, color: CalmCityStyle.ink.color.opacity(lighting.shadowOpacity * 0.45))
                }
            }
        } else {
            for mass in halls {
                if let shadow = Self.realtimeShadowQuad(
                    x: plot.x + mass.x,
                    y: plot.y + mass.y,
                    bw: mass.w,
                    bd: mass.d,
                    h: mass.roofH,
                    lighting: lighting,
                    offsetScale: civicKey != nil ? 0.42 : 1.0
                ) {
                    fill(
                        context: &context,
                        shadow,
                        color: CalmCityStyle.ink.color.opacity(lighting.shadowOpacity * (civicKey != nil ? 0.50 : 1.0))
                    )
                }
            }
        }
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
                                      height: mass.h + 0.72, sample: sample)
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
        func tree(_ tree: Tree, formal: Bool, compact: Bool = false) {
            let local = Tree(
                x: compact ? plot.w * 0.5 + (tree.x - plot.x - plot.w * 0.5) * 0.62 : tree.x - plot.x,
                y: compact ? plot.d * 0.5 + (tree.y - plot.y - plot.d * 0.5) * 0.62 : tree.y - plot.y,
                size: compact ? tree.size * 0.85 : tree.size
            )
            CitySpriteAtlas.withHeroLightOriginOffset(CGPoint(x: dx, y: dy), worldZ: slabZ) {
                drawTree(context: &ctx, tree: local, sample: sample, lollipop: formal, band: band, wind: wind)
            }
            if let hitSink {
                let rect = treeVisualBounds(local, band: band, lollipop: formal).offsetBy(dx: dx, dy: hitDY)
                let x = local.x + plot.x, y = local.y + plot.y
                let leafZ = (IsoProjection.project(x, y).y - rect.midY) / IsoProjection.fz
                let box = Self.treeDepthBox(x: x, y: y, size: local.size, baseZ: slabZ).box
                hitSink.record(CitySceneEntity(
                    sortKey: box.centroidKey, box: box, projectedVisualBounds: rect,
                    hitTarget: .tree(x: x, y: y, z: leafZ,
                                     bloomingCherry: Self.treeSpecies(for: local, lollipop: formal).blooming)
                ))
            }
        }
        var drewCivicSprite = false
        if let civicKey {
            let minX = halls.map(\.x).min() ?? 0
            let maxX = halls.map { $0.x + $0.w }.max() ?? 22
            let minY = halls.map(\.y).min() ?? 0
            let maxY = halls.map { $0.y + $0.d }.max() ?? 16
            let center = IsoProjection.project((minX + maxX) / 2 + hallNudge, (minY + maxY) / 2 + hallNudge, 0)
            let cpuBucket = plot.cpuBucket ?? 0
            let litFraction = (state == .allocated && cpuBucket > 0) ? max(0.25, Double(cpuBucket) / 4.0) : 0
            if let entry = spriteAtlas.entry(forKey: civicKey) {
                drawCivicHallContactSeam(
                    context: &ctx,
                    type: type,
                    halls: halls,
                    center: center,
                    entry: entry,
                    opacity: 0.30
                )
            }
            if spriteAtlas.drawStaticSprite(key: civicKey, context: &ctx, at: center, sample: sample, litFraction: litFraction) {
                if hitSink != nil, let rect = spriteAtlas.projectedSpriteBounds(key: civicKey, at: center) {
                    let box = CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z0: slabZ, z1: slabZ + 14)
                    hitSink?.record(CitySceneEntity(
                        sortKey: box.centroidKey, box: box, projectedVisualBounds: rect.offsetBy(dx: dx, dy: hitDY),
                        hitTarget: onFloatingIsland ? .civicIsland(plot.id) : .plot(plot.id)
                    ))
                }
                if type == .courtyard {
                    drawCivicFountain(context: &ctx, sample: sample, band: band, time: time)
                }
                for t in plot.trees {
                    tree(t, formal: t.y >= plot.y + 12, compact: onFloatingIsland)
                }
                drewCivicSprite = true
            }
        }
        if !drewCivicSprite {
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
                drawCivicFountain(context: &ctx, sample: sample, band: band, time: time)
                for t in plot.trees where t.y < plot.y + 12 { tree(t, formal: false) }
                shell(right, flatLid: true)
                operation(right, main: false)
            }
            for t in plot.trees where t.y >= plot.y + 12 { tree(t, formal: true) }
        }
        if renderStyle == .voxel, band == .street, type == .workshop {
            let x = plot.w * 0.69, y = plot.d * 0.74
            CitySpriteAtlas.withHeroLightOriginOffset(CGPoint(x: dx, y: dy), worldZ: slabZ) {
                drawWorkshopRack(context: &ctx, x: x, y: y, load: cpuLoad, time: time)
            }
        }
        let silo = type.silo
        let islandKey = civicIslandSpriteKey(for: plot)
        let siloOffset = civicIslandSiloOffset(for: plot, islandKey: islandKey)
        let shiftedSilo = CivicMass(
            x: silo.x + siloOffset.dx,
            y: silo.y + siloOffset.dy,
            w: silo.w,
            d: silo.d,
            h: silo.h,
            roofH: silo.roofH,
            facade: silo.facade
        )
        if let siloKey = spriteAtlas.firstAvailableKey([
            "building.civic.silo.\(state.rawValue)",
            "building.civic.silo",
        ]) {
            let siloCenter = IsoProjection.project(
                shiftedSilo.x + shiftedSilo.w / 2,
                shiftedSilo.y + shiftedSilo.d / 2,
                0
            )
            let memLit = Double(plot.memoryBucket ?? 0) / 4.0
            if let siloEntry = spriteAtlas.entry(forKey: siloKey) {
                let wPt = CGFloat(siloEntry.worldWidth ?? 2.8) * IsoProjection.s
                let aspect = CGFloat(siloEntry.pixelHeight ?? 320) / CGFloat(max(1, siloEntry.pixelWidth ?? 138))
                let hPt = wPt * aspect
                let ay = CGFloat(siloEntry.anchorY ?? 0.88)
                let bottomY = siloCenter.y + (1 - ay) * hPt + 0.7
                let rx = wPt * 0.52
                let ry = rx * (IsoProjection.fy / IsoProjection.s) * 0.65
                ctx.fill(
                    Path(ellipseIn: CGRect(x: siloCenter.x - rx, y: bottomY - ry * 1.9, width: rx * 2, height: ry * 2)),
                    with: .color(CalmCityStyle.ink.color.opacity(0.30))
                )
            }
            if spriteAtlas.drawStaticSprite(key: siloKey, context: &ctx, at: siloCenter, sample: sample, litFraction: memLit) {
                if hitSink != nil { recordMass(shiftedSilo, sprite: spriteAtlas.projectedSpriteBounds(key: siloKey, at: siloCenter)) }
            } else {
                drawCivicSilo(context: &ctx, silo: shiftedSilo, memoryBucket: plot.memoryBucket, sample: sample, lighting: lighting)
                recordMass(shiftedSilo)
            }
        } else {
            drawCivicSilo(context: &ctx, silo: shiftedSilo, memoryBucket: plot.memoryBucket, sample: sample, lighting: lighting)
            recordMass(shiftedSilo)
        }
        if band != .province, !onFloatingIsland {
            drawFlowerDots(context: &context, plot: plot, sample: sample)
            drawCornerPlanters(context: &context, plot: plot, sample: sample, lighting: lighting)
        }
    }

    private func drawCivicDoor(context: inout GraphicsContext, mass: CivicMass, mode: CityMode, sample: CityPalette.Sample) {
        let x = mass.x + (mass.w - 1.6) / 2, y = mass.y + mass.d, h = min(1.6, mass.h * 0.62)
        let trim = nightified(DistrictStyle.Civic.trimPaper, sample: sample)
        let ink = nightified(CalmCityStyle.ink, sample: sample)
        civicFace(context: &context, x: x - 0.15, y: y, w: 1.9, bottom: 0, top: h + 0.15, color: trim)
        civicFace(context: &context, x: x, y: y, w: 1.6, bottom: 0, top: h,
                  color: mode == .vacant ? ink.opacity(0.55) : trim)
        if mode == .vacant {
            for direction: CGFloat in [-1, 1] {
                let hinge = direction < 0 ? x : x + 1.6
                outlinedFacet(context: &context, [IsoProjection.project(hinge, y), IsoProjection.project(hinge + direction * 0.18, y + 0.6),
                                                  IsoProjection.project(hinge + direction * 0.18, y + 0.6, h), IsoProjection.project(hinge, y, h)],
                              color: trim)
            }
        } else {
            stroke(context: &context, [IsoProjection.project(x + 0.8, y), IsoProjection.project(x + 0.8, y, h)],
                   color: Self.outlineInk, width: 0.6)
            if mode == .lit {
                civicFace(context: &context, x: x + 0.08, y: y, w: 1.44, bottom: h * 0.73, top: h - 0.05,
                          color: CalmCityStyle.marigold.color)
            }
        }
    }

    private func drawCivicFountain(context: inout GraphicsContext, sample: CityPalette.Sample, band: ZoomBand,
                                   time: TimeInterval) {
        let x: CGFloat = 11, y: CGFloat = 10.6
        let anchor = IsoProjection.project(x, y)
        let light = sample.night > 0.2 ? 0.5 : 0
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
        let basin = Self.civicEllipse(x: x, y: y, z: 0.10, width: 2.05, height: 1.08, vertical: false)
        let water = Self.civicEllipse(x: x, y: y, z: 0.14, width: 1.62, height: 0.81, vertical: false)
        let foam = nightified(Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.8), sample: sample, attenuation: 0.62)
        context.fill(basin, with: .color(nightified(DistrictStyle.Civic.limestone, sample: sample)))
        context.stroke(basin, with: .color(Self.outlineInk), lineWidth: 0.7)
        context.fill(water, with: .color(nightified(CalmCityStyle.water, sample: sample)))
        let mouth = IsoProjection.project(x, y, 0.42)
        stroke(context: &context, [IsoProjection.project(x, y, 0.13), mouth],
               color: nightified(DistrictStyle.Civic.limestone, sample: sample), width: 1.1)
        var jets = Path(), spray = Path()
        for jet in 0..<3 {
            let angle = Double(jet) * 2 * .pi / 3
            let u = CGFloat(cos(angle)), v = CGFloat(sin(angle))
            let fall = IsoProjection.project(x + u * 0.6, y + v * 0.6, 0.14)
            let arc = IsoProjection.project(x + u * 0.35, y + v * 0.35, 1.03)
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
        drawVoxel(context: &context, key: "prop.server-rack", at: IsoProjection.project(x, y), shadow: false) {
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
        context.stroke(frame, with: .color(Self.outlineInk), lineWidth: 0.8)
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
        outlinedFacet(context: &context, [a, b, peak], color: roof.top.color)
        outlinedFacet(context: &context, [e, a, peak], color: roof.top.color)
        outlinedFacet(context: &context, [b, c, peak], color: roof.right.color)
        outlinedFacet(context: &context, [c, e, peak], color: roof.left.color)
        let bucket = memoryBucket ?? 0
        let level = 0.3 + (h - 0.6) * CGFloat(bucket) / 4
        if bucket < 4 {
            civicFace(context: &context, x: x + 0.18, y: y + d, w: w - 0.36, bottom: level, top: h - 0.3,
                      color: CalmCityStyle.ink.color.opacity(0.18))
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
        let door = facade(false, 0.32, 0.68, 0.72, doorHeight)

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
                        IsoProjection.project(x + w * edge, frontY, 0.72),
                        IsoProjection.project(x + w * (edge + outward), frontY + 0.55, 0.72),
                        IsoProjection.project(x + w * (edge + outward), frontY + 0.55, doorHeight),
                        IsoProjection.project(x + w * edge, frontY, doorHeight),
                    ], color: trim)
                }
            } else {
                fill(context: &context, facade(false, 0.36, 0.64, 0.82, doorHeight - 0.15), color: CalmCityStyle.marigold.color.opacity(0.9))
                // Raised rooftop extractors give operating buildings a distinct
                // industrial silhouette even when individual windows are subpixel.
                for vent in 0..<3 {
                    let vx = x + w * (0.20 + CGFloat(vent) * 0.22)
                    outlinedVoxelBox(
                        context: &context, x: vx, y: y + d * 0.50,
                        w: w * 0.13, d: d * 0.22, h: height + 1.35, z0: height + 0.5,
                        top: trim, se: steel, sw: ink, outlineWidth: 0.7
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

            fill(context: &context, facade(false, 0.18, 0.82, 0.75, height * 0.61), color: ink)
            fill(context: &context, facade(false, 0.21, 0.79, 0.78, height * 0.59), color: steel)
            for slat in 1..<6 {
                let z = 0.8 + CGFloat(slat) * (height * 0.59 - 0.8) / 6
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
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.4
                )
            }
            for plank in 0..<3 {
                outlinedVoxelBox(
                    context: &context, x: x + w * 0.12, y: y + d * (0.24 + CGFloat(plank) * 0.13),
                    w: w * 0.48, d: d * 0.09, h: height + 0.94, z0: height + 0.72,
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.4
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
                stroke(context: &context, [sitePoint(a, 0.12, 0.72), sitePoint(a, 0.12, deckTop + 1.0)], color: steel, width: 0.85)
            }
            for level in 1...levels {
                let z = 0.72 + CGFloat(level) * (deckTop - 0.72) / CGFloat(levels)
                let previous = 0.72 + CGFloat(level - 1) * (deckTop - 0.72) / CGFloat(levels)
                // The deck casts a small contact shadow on its host wall.
                fill(context: &context, [
                    sitePoint(0.07, 0.01, z - 0.38), sitePoint(0.94, 0.01, z - 0.38),
                    sitePoint(0.94, 0.01, z), sitePoint(0.07, 0.01, z),
                ], color: ink.opacity(0.22))
                outlinedVoxelBox(
                    context: &context, x: x + w * 0.06, y: frontY + 0.08,
                    w: w * 0.89, d: outer + 0.12, h: z, z0: z - 0.16,
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.45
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
            for rail: CGFloat in [0.14, 0.26] {
                stroke(context: &context, [
                    sitePoint(rail, outer + 0.04, 0.76),
                    sitePoint(rail + 0.06, outer + 0.04, deckTop + 0.35),
                ], color: tube, width: 0.95)
            }
            let rungs = min(12, max(4, Int(height / 1.2)))
            for rung in 1..<rungs {
                let fraction = CGFloat(rung) / CGFloat(rungs)
                let z = 0.76 + fraction * (deckTop + 0.35 - 0.76)
                stroke(context: &context, [
                    sitePoint(0.14 + fraction * 0.06, outer + 0.05, z),
                    sitePoint(0.26 + fraction * 0.06, outer + 0.05, z),
                ], color: tube, width: 0.7)
            }
            for a: CGFloat in [0.09, 0.50, 0.91] {
                let px = x + w * a
                outlinedVoxelBox(
                    context: &context, x: px - 0.18, y: frontY + outer - 0.18,
                    w: 0.36, d: 0.36, h: 0.87, z0: 0.72,
                    top: timber, se: timberEdge, sw: timberEdge, outlineWidth: 0.35
                )
                outlinedVoxelBox(
                    context: &context, x: px - 0.055, y: frontY + outer - 0.055,
                    w: 0.11, d: 0.11, h: deckTop + 1.0, z0: 0.87,
                    top: tube, se: steel, sw: tube, outlineWidth: 0.3
                )
            }
            // A freestanding striped barrier blocks the shuttered entrance.
            let barrierY = outer + 0.22
            for a: CGFloat in [0.25, 0.75] {
                stroke(context: &context, [sitePoint(a, barrierY, 0.72), sitePoint(a, barrierY, 2.12)], color: timberEdge, width: 1.5)
            }
            fill(context: &context, [
                sitePoint(0.20, barrierY, 1.15), sitePoint(0.80, barrierY, 1.15),
                sitePoint(0.80, barrierY, 1.95), sitePoint(0.20, barrierY, 1.95),
            ], color: amber)
            for stripe in 0..<5 {
                let a = 0.23 + CGFloat(stripe) * 0.10
                fill(context: &context, [
                    sitePoint(a, barrierY + 0.01, 1.15), sitePoint(a + 0.045, barrierY + 0.01, 1.15),
                    sitePoint(a + 0.10, barrierY + 0.01, 1.95), sitePoint(a + 0.055, barrierY + 0.01, 1.95),
                ], color: ink)
            }
        case .unknown:
            // Architectural detail recedes behind frosted faces and a low
            // roof-hugging veil. No invented damage or asserted occupation.
            let fog = RGB(r: 185, g: 199, b: 203)
            for side in [false, true] {
                var face = Path()
                face.addLines(facade(side, 0, 1, 0.72, height + 0.4))
                face.closeSubpath()
                context.fill(face, with: .linearGradient(
                    Gradient(colors: [
                        nightified(fog, sample: sample, attenuation: 0.35).opacity(0.86),
                        nightified(fog, sample: sample, attenuation: 0.5).opacity(0.40),
                    ]),
                    startPoint: IsoProjection.project(x + w / 2, frontY, height),
                    endPoint: IsoProjection.project(x + w / 2, frontY, 0.72)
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



    /// Boxy street-corner planters with a leafy mound soften the empty plot
    /// aprons. Placement is pure plot geometry, so the retained base stays
    /// byte-identical when jobs change.
    private func drawCornerPlanters(
        context: inout GraphicsContext,
        plot: CityPlot,
        sample: CityPalette.Sample,
        lighting: CityLighting.Sample
    ) {
        let planterTone = Self.mixed(CalmCityStyle.paper, CalmCityStyle.coral, 0.35)
        let faces = CityPalette.faceColors(base: planterTone, sample: sample, lighting: lighting, nightAttenuation: 0.92)
        for corner in 0..<2 {
            let hash = UInt(bitPattern: Self.byteHash("\(plot.id)-planter-\(corner)"))
            guard hash % 3 != 0 else { continue }
            let px = corner == 0 ? plot.x + 0.55 : plot.x + plot.w - 1.3
            let py = plot.y + plot.d - 1.3
            outlinedVoxelBox(
                context: &context,
                x: px, y: py, w: 0.75, d: 0.75,
                h: 1.25, z0: 0.7,
                top: faces.top.color, se: faces.right.color, sw: faces.left.color,
                outlineWidth: 0.55
            )
            let mound = IsoProjection.project(px + 0.38, py + 0.38, 1.55)
            let leaf = hash % 2 == 0 ? CalmCityStyle.leaf : CalmCityStyle.blossom
            context.fill(
                Path(ellipseIn: CGRect(x: mound.x - 0.95, y: mound.y - 0.85, width: 1.9, height: 1.7)),
                with: .color(nightified(leaf, sample: sample, attenuation: 0.6))
            )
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
            let p = IsoProjection.project(fx, fy, 0.74)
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
                0.72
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
                         top: faces.top.color, se: faces.right.color, sw: faces.left.color, outlineWidth: 0.8)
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
        outlinedFacet(context: &context, [p(0, 0, eaveH), ridge0, ridge1, nearL], color: roof.top.color)
        outlinedFacet(context: &context, [nearL, nearR, ridge1], color: (alongY ? wall.left : wall.right).color)
        outlinedFacet(context: &context, [ridge0, p(span, 0, eaveH), nearR, ridge1], color: (alongY ? roof.right : roof.left).color)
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
            outlinedFacet(context: &context, [IsoProjection.project(start, y, baseH), ridge, peak, low], color: zinc.top.color)
            outlinedFacet(context: &context, [ridge, IsoProjection.project(end, y, baseH), sill, peak], color: slate.right.color)
            outlinedFacet(context: &context, [low, sill, peak], color: slate.left.color)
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

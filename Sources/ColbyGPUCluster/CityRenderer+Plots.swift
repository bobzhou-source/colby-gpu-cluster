import AppKit
import SwiftUI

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

    func buildingSpriteKey(for plot: CityPlot, buildingIndex: Int) -> String? {
        guard !plot.isCivic, ruinTier(for: plot) == nil, power.stage(for: plot.id) == .maintained else { return nil }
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

    private func roomFraction(for id: BuildingID, sample: CityPalette.Sample) -> Double {
        guard let plan = buildingPlans[id], plan.roomCapacity > 0 else { return 0 }
        let powered = !power.brownout(id.plotID)
        let mask = RoomEmissionMask(plan: plan, occupied: occupiedRooms, powered: powered,
                                    light: CityWindowLight(darkness: sample.night))
        return Double(mask.roomCount) / Double(plan.roomCapacity)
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
        if renderStyle == .sprites && shadowLighting == nil && band != .province {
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
            let working = policy.permitsScaffoldWork(brownout: power.brownout(plot.id))
            if renderStyle == .sprites && shadowLighting == nil && working {
                drawConstructionHammerer(context: &context, plot: plot, rising: rising, date: date, sample: sample)
            }
            drawConstructionSiteProps(context: &context, plot: plot, rising: rising, date: date, sample: sample,
                                      speedMultiplier: speedMultiplier, working: working)
            if let first = rising.first {
                drawConstructionCrane(context: &context, plot: plot, building: first.building, date: date, sample: sample)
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
                let conePoint = IsoProjection.project(post.point.x, post.point.y, 0.02)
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

    private func drawConstructionCrane(
        context: inout GraphicsContext, plot: CityPlot, building: BuildingSpec, date: Date, sample: CityPalette.Sample
    ) {
        let x = plot.x + building.ox, y = plot.y + building.oy, z = CityScale.plotSlabHeight
        if renderStyle == .sprites {
            guard shadowLighting == nil else { return }
            _ = spriteAtlas.drawAnySprite(
                key: "prop.crane", context: &context,
                at: IsoProjection.project(x + building.bw + 0.9, y + 0.4, z),
                time: date.timeIntervalSinceReferenceDate, reduceMotion: reduceMotion,
                sample: sample, litFraction: 0.25
            )
            return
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

    /// Staged site props: a materials pallet with crates beside the first
    /// rising shell, kept to one stack per plot so busy sites stay readable.
    private func drawConstructionSiteProps(
        context: inout GraphicsContext,
        plot: CityPlot,
        rising: [(building: BuildingSpec, from: CGFloat, to: CGFloat)],
        date: Date,
        sample: CityPalette.Sample,
        speedMultiplier: Double,
        working: Bool
    ) {
        guard let first = rising.first else { return }
        let b = first.building
        let pallet = CityScale.Prop.loadingPallet
        let px = min(plot.x + b.ox + b.bw + 0.95, plot.x + plot.w - pallet.length / 2)
        let py = plot.y + b.oy + b.bd * 0.35
        let baseZ = CityScale.plotSlabHeight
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
                    reduceMotion: reduceMotion || !working,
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

    /// The sprite style uses the same deck/bed transform as the voxel rock.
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
        let pose = sitePose(for: plot)
        let tier = ruinTier(for: plot)
        let load = pose.powered ? min(1, max(0, cpuLoad)) : 0
        var lifted = context
        lifted.translateBy(x: 0, y: -pose.lift * IsoProjection.fz)
        var ground = context
        drawCivicIsland(context: &ground, plot: plot, pose: pose, sample: sample,
                        time: wind?.date.timeIntervalSinceReferenceDate ?? 0, load: load)
        if let hitSink {
            let box = pose.islandBox
            hitSink.record(CitySceneEntity(sortKey: box.centroidKey, box: box,
                                           hitTarget: .civicIsland(plot.id), hitsProjectedBox: true))
        }
        let decay = power.stage(for: plot.id)
        if let tier, tier.dark, decay < .overgrown {
            drawRuinPodium(context: &lifted, plot: plot, z: CivicArchetype.slabHeight, tier: tier, sample: sample)
        }
        drawSuccession(context: &lifted, plot: plot, z: CivicArchetype.slabHeight, stage: decay, sample: sample)
        guard decay != .reclaimed else { return }
        drawCivicPlot(context: &lifted, plot: plot, sample: sample, lighting: lighting, band: band, wind: wind,
                      pose: pose, cpuLoad: load, hitSink: hitSink)
    }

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
        let brownout = power.brownout(plot.id)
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

        func graded(_ context: GraphicsContext, local: Bool = false) -> GraphicsContext {
            var ctx = context
            if local { ctx.translateBy(x: offset.x, y: offset.y - slabZ * IsoProjection.fz) }
            if brownout { ctx.addFilter(.brightness(-0.19)) }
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
                var ground = graded(ctx)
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
                var receiver = graded(ctx, local: true)
                receiver.clip(to: Self.surfacePath(x: 0, y: 0, w: plot.w, d: plot.d, z: 0))
                for index in 0..<hallCount {
                    caster.drawVoxelCivicHalls(context: &receiver, plot: plot, sample: sample, shadow: true,
                                              courtyardWing: hasWings ? index : nil)
                }
                caster.drawVoxelCivicSilo(context: &receiver, plot: plot, sample: sample, shadow: true)
                for tree in trees {
                    let local = Tree(x: tree.x - plot.x, y: tree.y - plot.y, size: tree.size)
                    drawTreeShadow(context: &receiver, tree: local, lighting: lighting, lollipop: tree.y >= plot.y + 12)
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
                var body = graded(ctx, local: true)
                CitySpriteAtlas.withHeroLightOriginOffset(offset, worldZ: slabZ) {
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
                var body = graded(ctx, local: true)
                CitySpriteAtlas.withHeroLightOriginOffset(offset, worldZ: slabZ) {
                    drawTree(context: &body, tree: local, sample: sample, lollipop: formal, band: band, wind: wind)
                }
            }
        }
        if hasFountain {
            let prop = propBox(fountain, CityScale.Prop.fountain)
            if visible.intersects(prop.projectedBounds) {
                queue.enqueue(CitySceneEntity(id: "\(islandID).fountain", sortKey: prop.centroidKey, box: prop)) { [self] ctx in
                    var body = graded(ctx, local: true)
                    if pose.powered {
                        drawCivicFountain(context: &body, sample: sample, band: band, time: time, cpuLoad: cpuLoad,
                                          heroOffset: offset, slabZ: slabZ)
                    } else {
                        CitySpriteAtlas.withHeroLightOriginOffset(offset, worldZ: slabZ) {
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
                    var body = graded(ctx, local: true)
                    CitySpriteAtlas.withHeroLightOriginOffset(offset, worldZ: slabZ) {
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
                var body = graded(ctx, local: true)
                CitySpriteAtlas.withHeroLightOriginOffset(offset, worldZ: slabZ) {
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
                drawTreeShadow(context: &meadow, tree: tree, lighting: lighting, z: 0)
            }
            return
        }
        let tier = ruinTier(for: plot)
        let ruined = tier?.dark == true || decay == .derelict
        let hasPlazaTexture = renderStyle == .sprites && !ruined && spriteAtlas.hasSprite(key: "ground.plaza")
        let pixelArtActive = renderStyle == .voxel || hasPlazaTexture || (spriteAtlas.isEnabled && spriteAtlas.spriteCount > 0)
        let stoneSideBase = ruined ? RGB(r: 105, g: 100, b: 102)
            : Self.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.road, 0.55)
        let slabTop = ruined ? RGB(r: 163, g: 149, b: 130) : CalmCityStyle.paper
        let slabSide = ruined || pixelArtActive ? stoneSideBase : CalmCityStyle.road
        let slabZ = CityScale.plotSlabHeight
        if renderStyle == .voxel {
            let w = CityScale.texels(plot.w)
            let d = CityScale.texels(plot.d)
            let h = CityScale.texels(slabZ)
            let detailed = band != .province && !ruined
            drawVoxel(context: &context, key: "plot.podium.\(w).\(d).\(h).\(ruined).\(detailed)",
                      at: IsoProjection.project(plot.x, plot.y), scale: 1, nearbyLights: false) {
                CityVoxelProps.plotPodium(width: w, depth: d, height: h, ruined: ruined, detailed: detailed)
            }
        } else {
            box(context: &context, x: plot.x, y: plot.y, w: plot.w, d: plot.d, h: slabZ,
                top: nightified(slabTop, sample: sample),
                se: nightified(slabSide, sample: sample),
                sw: nightified(slabSide, sample: sample, attenuation: 1.06))
        }
        let plazaTop = Self.surfacePath(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z: slabZ)
        if renderStyle != .voxel && !ruined && (hasPlazaTexture || pixelArtActive) {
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
        if storm && renderStyle != .voxel {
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
        if renderStyle != .voxel {
            stroke(context: &context, [IsoProjection.project(x, y, trimZ), IsoProjection.project(farX, y, trimZ),
                                       IsoProjection.project(farX, farY, trimZ), IsoProjection.project(x, farY, trimZ),
                                       IsoProjection.project(x, y, trimZ)],
                   color: (hasPlazaTexture || pixelArtActive)
                    ? nightified(CalmCityStyle.ink, sample: sample).opacity(0.18)
                    : nightified(Self.mixed(CalmCityStyle.road, CalmCityStyle.paper, 0.4), sample: sample),
                   width: 0.6)
        }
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
        if voxelFrame != nil || tier != nil || decay != .maintained {
            voxelFrame?.drawPools(context: &receiver, receiver: LightReceiver(
                footprint: CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d), elevation: slabZ, material: .podium))
            shadows?.drawPodium(plot, in: &receiver)
            let caster = shadowPainter(lighting)
            for building in casters where shadows?.isRising(building, on: plot) != true {
                let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: stage)
                caster.drawVoxelPavilion(context: &receiver, plot: plot, building: building, pavilion: pavilion)
            }
            drawPlotGroundDecorations(context: &receiver, plot: plot, stage: stage, sample: sample, lighting: lighting, band: band)
            return
        }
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
        drawBuildingLightPools(
            context: &receiver,
            pavilions: pavilions,
            plot: plot,
            lighting: lighting,
            sample: sample,
            band: band
        )
        shadows?.drawPodium(plot, in: &receiver)
        for building in casters where shadows?.isRising(building, on: plot) != true {
            Self.boxShadow(in: &receiver, footprint: buildingFootprint(building, on: plot),
                           height: pavilionHeight(building, stage: stage), z: slabZ, lighting: lighting)
        }
        drawPlotGroundDecorations(context: &receiver, plot: plot, stage: stage, sample: sample, lighting: lighting, band: band)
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
        let delta = lighting.displacement(height: slabZ)
        for plot in scape.sortedPlots where !plot.isCivic
            && staticPaths.renderBoundsByPlotID[plot.id, default: .null].intersects(casterRect) {
            let decay = power.stage(for: plot.id)
            guard decay != .reclaimed else { continue }
            let stage = densityStage(for: plot)
            let isVoxel = voxelFrame != nil || ruinTier(for: plot) != nil || decay != .maintained
            func drawBox(_ building: BuildingSpec, height: CGFloat, opacity: Double = 1) {
                var layer = street
                layer.opacity *= opacity
                let base = buildingFootprint(building, on: plot).offsetBy(dx: delta.width, dy: delta.height)
                Self.boxCast(in: &layer, footprint: base, height: height, z: 0, lighting: lighting)
            }
            var rising: [BuildingSpec] = []
            if decay == .maintained, ruinTier(for: plot) == nil, let transition = construction[plot.id], date >= transition.start {
                let items = Self.constructionRising(plot: plot, transition: transition)
                let progress = Self.constructionProgress(transition, at: date)
                for (slot, item) in items.enumerated() {
                    let eased = Self.constructionEase(progress: progress, slot: slot, count: items.count)
                    let opacity = reduceMotion ? Double(eased) : 1
                    if isVoxel {
                        guard let pavilion = risingVoxelPavilion(item, on: plot, transition: transition, eased: eased, sample: sample)
                        else { continue }
                        var layer = street
                        layer.opacity *= opacity
                        caster.drawPavilionCast(context: &layer, plot: plot, building: item.building,
                                                pavilion: pavilion, lighting: lighting, streetRect: streetRect)
                    } else {
                        let height = reduceMotion ? item.to : item.from + (item.to - item.from) * eased
                        guard height > 0.01 else { continue }
                        drawBox(item.building, height: height, opacity: opacity)
                    }
                    rising.append(item.building)
                }
            }
            let pavilions = visiblePavilions(for: plot)
            let limit = CityRenderPolicies.shadowCasterCount(buildingCount: pavilions.count, band: band)
            for building in pavilions.prefix(limit) where !rising.contains(building) {
                if isVoxel {
                    let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: stage)
                    caster.drawPavilionCast(context: &street, plot: plot, building: building,
                                            pavilion: pavilion, lighting: lighting, streetRect: streetRect)
                } else {
                    drawBox(building, height: pavilionHeight(building, stage: stage))
                }
            }
        }
    }

    private func buildingFootprint(_ building: BuildingSpec, on plot: CityPlot) -> CGRect {
        CGRect(x: plot.x + building.ox, y: plot.y + building.oy, width: building.bw, height: building.bd)
    }

    private func pavilionHeight(_ building: BuildingSpec, stage: Int) -> CGFloat {
        let tiers = max(1, building.tiers.count)
        let visible = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tiers, stage: stage)
        let fraction = visible < tiers && building.tiers.indices.contains(visible - 1) ? building.tiers[visible - 1].f1 : 1
        return min(building.h, Self.maxBuildingWorldHeight) * fraction
    }

    private func drawPlotGroundDecorations(
        context: inout GraphicsContext, plot: CityPlot, stage: Int, sample: CityPalette.Sample,
        lighting: CityLighting.Sample, band: ZoomBand
    ) {
        for tree in plot.trees where CityDensity.isRevealed(tree.revealStage, at: stage) {
            drawTreeShadow(context: &context, tree: tree, lighting: lighting, z: CityScale.plotSlabHeight)
        }
        if power.stage(for: plot.id) < .overgrown {
            drawPlotSlabDecorations(context: &context, plot: plot, sample: sample, band: band)
        }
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
        band: ZoomBand,
        wind: TreeWind? = nil,
        hitSink: CitySceneHitSink? = nil
    ) {
        let decay = power.stage(for: plot.id)
        guard decay != .reclaimed else { return }
        var context = parent
        let stage = densityStage(for: plot)
        if renderStyle == .voxel || ruinTier(for: plot) != nil || decay != .maintained {
            let pavilion = voxelPavilion(for: plot, building: building, sample: sample, stage: stage)
            if renderStyle == .voxel {
                drawVoxelPavilion(context: &context, plot: plot, building: building, pavilion: pavilion,
                                  hitSink: band == .province ? nil : hitSink)
                if band != .province, pavilion.telemetryRoof,
                   let block = telemetry?[plot.id],
                   block.vramFraction != nil || block.isOwn || block.freeingSoonSeconds != nil {
                    drawTelemetryRoof(context: &context, plot: plot, building: building, pavilion: pavilion,
                                      block: block, hitSink: hitSink)
                }
            } else {
                let origin = CityVoxelBuildings.origin(plot: plot, building: building)
                let at = IsoProjection.project(origin.x, origin.y)
                drawRuinStamp(context: &context, key: pavilion.key(plotID: plot.id), at: at, sample: sample) {
                    pavilionStack(plot: plot, building: building, pavilion: pavilion)
                }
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
            return
        }
        let chimneyHost = visiblePavilions(for: plot).max(by: { $0.h < $1.h })
        let district = CityAtlasLayout.kind(for: plot.node)
        let state = CalmCityStyle.buildingState(for: plot)
        let tierCount = max(1, building.tiers.count)
        let visibleTiers = CityDensity.visibleTierCount(revealStage: building.revealStage, tierCount: tierCount, stage: stage)
        let complete = visibleTiers >= tierCount
        let sx = plot.x + building.ox, sy = plot.y + building.oy
        let buildingIndex = pavilionSlot(for: plot, building: building)
        let id = BuildingID(plotID: plot.id, slot: buildingIndex)
        let occupancy = roomFraction(for: id, sample: sample)
        let spriteKey = buildingSpriteKey(for: plot, buildingIndex: buildingIndex)
        let stalled = telemetry?[plot.id]?.isStalled == true
        if complete, let spriteKey {
            let entry = spriteAtlas.entry(forKey: spriteKey)
            let scaleMult = entry?.footprintWidth.map { $0 > 0 ? (building.bw + building.bd) / CGFloat($0) : 1 } ?? 1
            let anchor = IsoProjection.project(sx + building.bw / 2, sy + building.bd / 2, CityScale.plotSlabHeight)
            if spriteAtlas.drawStaticSprite(
                key: spriteKey,
                context: &context,
                at: anchor,
                sample: sample,
                litFraction: occupancy,
                scaleMultiplier: scaleMult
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
        faces.left = CityPalette.localLightLift(faces.left, lighting: lighting, utilization: occupancy)
        faces.right = CityPalette.localLightLift(faces.right, lighting: lighting, utilization: occupancy)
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
        // Cap each landed tier; the live rising shell is the only capless pose.
        let lidBase = CalmCityStyle.roofBase(wall: base)
        let lidFaces = CityPalette.faceColors(base: lidBase, sample: sample, lighting: lighting, nightAttenuation: 0.92)
        let overhang: CGFloat = 0.22
        let lidZ = height + 0.5
        outlinedVoxelBox(
            context: &context,
            x: sx - overhang, y: sy - overhang,
            w: building.bw + overhang * 2, d: building.bd + overhang * 2,
            h: lidZ, z0: height, top: lidFaces.top.color, se: lidFaces.right.color, sw: lidFaces.left.color,
            outlineWidth: 0.8, ink: outlineInk(sample)
        )
        let near = IsoProjection.project(sx + building.bw + overhang, sy + building.bd + overhang, lidZ)
        let sunEdge = sample.diffuseLeft >= sample.diffuseRight
            ? IsoProjection.project(sx - overhang, sy + building.bd + overhang, lidZ)
            : IsoProjection.project(sx + building.bw + overhang, sy - overhang, lidZ)
        stroke(context: &context, [near, sunEdge], color: CalmCityStyle.paper.color.opacity(0.35 - 0.23 * sample.night), width: 0.6)
        if complete, crown > 0 {
            outlinedVoxelBox(context: &context, x: sx + building.bw * 0.14, y: sy + building.bd * 0.14,
                             w: building.bw * 0.72, d: building.bd * 0.72, h: lidZ + crown, z0: lidZ,
                             top: lidFaces.top.color, se: lidFaces.right.color, sw: lidFaces.left.color,
                             outlineWidth: 0.8, ink: outlineInk(sample))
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
        if let plan = buildingPlans[id] {
            drawPavilionWindows(context: &context, plot: plot, plan: plan, sample: sample)
        }
        if complete && !stalled {
            drawBuildingOperation(context: &context, plot: plot, x: sx, y: sy, w: building.bw, d: building.bd,
                                  height: height, floorZ: 0, sample: sample)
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
        let h = CityScale.texels(pavilionHeight(building, stage: densityStage(for: plot)))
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

    /// Emissive glazing bypasses diffuse wall shading; unlit glass follows the same palette night bucket.
    private struct CivicGlazing {
        let litCount: Int
        let warm: Color
        let cool: Color

        init(plot: CityPlot, sample: CityPalette.Sample, occupiedFraction: Double) {
            litCount = Int((Double(plot.civicArchetype.paneCount) * occupiedFraction).rounded(.up))
            warm = CityRenderer.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.45 + 0.55 * sample.night).color
            cool = CityRenderer.mixed(DistrictStyle.Civic.glassDay, DistrictStyle.Civic.glassNight, sample.night).color
        }

        func pane(_ index: Int) -> Color { index < litCount ? warm : cool }
    }

    /// Work in lot-local xy and z above the plinth. The layout's solids are
    /// also the hit geometry and the anchors used by live machinery.
    private func drawCivicPlot(context: inout GraphicsContext, plot: CityPlot, sample: CityPalette.Sample,
                               lighting: CityLighting.Sample, band: ZoomBand, wind: TreeWind?,
                               pose: SitePose, cpuLoad: Double, hitSink: CitySceneHitSink?) {
        let type = plot.civicArchetype, halls = type.halls
        let occupied = pose.powered ? roomFraction(for: BuildingID(plotID: plot.id, slot: 0), sample: sample) : 0
        let glass = CivicGlazing(plot: plot, sample: sample, occupiedFraction: occupied)
        let tier = ruinTier(for: plot)
        let decay = power.stage(for: plot.id)
        let ruined = tier != nil || decay != .maintained
        let state = CalmCityStyle.buildingState(for: plot)
        let onFloatingIsland = civicIslandKey(for: plot) != nil
        let hallNudge: CGFloat = onFloatingIsland ? civicIslandHallNudge : 0
        let civicKey = ruined ? nil : spriteAtlas.firstAvailableKey([
            "building.civic.\(type.rawValue).\(state.rawValue)",
            "building.civic.\(type.rawValue)",
        ])
        var ctx = context
        let time = reduceMotion ? 0 : wind?.date.timeIntervalSinceReferenceDate ?? 0
        let slabZ = pose.deckZ
        let dx = (plot.x - plot.y) * IsoProjection.s
        let dy = (plot.x + plot.y) * IsoProjection.fy
        let hitDY = dy - slabZ * IsoProjection.fz
        ctx.translateBy(x: dx, y: dy - CivicArchetype.slabHeight * IsoProjection.fz)

        // Preserve the atlas illustration's paint order for hit recording.
        func recordMass(_ mass: CivicMass, sprite: CGRect? = nil) {
            guard let hitSink else { return }
            let box = CityWorldBox(x: plot.x + mass.x, y: plot.y + mass.y, w: mass.w, d: mass.d, z0: slabZ, z1: slabZ + mass.roofH)
            hitSink.record(CitySceneEntity(
                sortKey: box.centroidKey, box: box, projectedVisualBounds: sprite?.offsetBy(dx: dx, dy: hitDY),
                hitTarget: .civicIsland(plot.id),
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
        func operation(_ mass: CivicMass) {
            if state == .unknown {
                // The fog is authored with a 0.72wu podium. Rebase its
                // origin to this hall's plaza surface.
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
        let siloOffset: (dx: CGFloat, dy: CGFloat) = ruined ? (0, 0)
            : civicIslandSiloOffset(for: plot, islandKey: civicIslandKey(for: plot))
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
        let siloKey = ruined ? nil : spriteAtlas.firstAvailableKey(["building.civic.silo.\(state.rawValue)", "building.civic.silo"])
        let siloCenter = IsoProjection.project(shiftedSilo.footprint.midX, shiftedSilo.footprint.midY)
        let siloRect = siloKey.flatMap { spriteAtlas.projectedSpriteBounds(key: $0, at: siloCenter) }
        if ruined {
            let caster = shadowPainter(lighting)
            caster.drawVoxelCivicHalls(context: &receiver, plot: plot, sample: sample, shadow: true)
            caster.drawVoxelCivicSilo(context: &receiver, plot: plot, sample: sample, shadow: true)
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
            if ruined {
                drawVoxelShadow(context: &receiver, key: "prop.fountain.dry",
                                at: IsoProjection.project(Self.civicFountainCenter.x, Self.civicFountainCenter.y)) {
                    CityVoxelProps.fountain(frame: 0, waterOn: false)
                }
            } else {
                Self.roundShadow(in: &receiver, at: IsoProjection.project(11, 10.6), radius: 1.2, height: 1.5, lighting: lighting)
            }
        }
        var drewCivicSprite = false
        if let civicKey {
            let litFraction = occupied
            if spriteAtlas.drawStaticSprite(key: civicKey, context: &ctx, at: center, sample: sample, litFraction: litFraction) {
                if hitSink != nil, let rect = hallBounds {
                    let box = CityWorldBox(x: plot.x, y: plot.y, w: plot.w, d: plot.d, z0: slabZ, z1: slabZ + 14)
                    hitSink?.record(CitySceneEntity(
                        sortKey: box.centroidKey, box: box, projectedVisualBounds: rect.offsetBy(dx: dx, dy: hitDY),
                        hitTarget: .civicIsland(plot.id)
                    ))
                }
                if type == .courtyard {
                    drawCivicFountain(context: &ctx, sample: sample, band: band, time: time, cpuLoad: cpuLoad,
                                  heroOffset: CGPoint(x: dx, y: dy), slabZ: slabZ)
                }
                for t in plot.trees {
                    tree(t, formal: t.y >= plot.y + 12, compact: onFloatingIsland)
                }
                drewCivicSprite = true
            }
        }
        if ruined {
            drawVoxelCivicHalls(context: &ctx, plot: plot, sample: sample, shadow: false)
            if let tier, decay == .maintained {
                let mouth = CityVoxelCivic.ruinAshAnchor(type, tier: tier)
                let wind = voxelFrame?.mood.wind ?? 0
                if tier == .abandoned {
                    drawRuinRibbon(context: &ctx, x: mouth.x, y: mouth.y, z: mouth.z, sample: sample, wind: wind)
                } else {
                    drawRuinAsh(context: &ctx, at: IsoProjection.project(mouth.x, mouth.y, mouth.z),
                                seed: CityRandom.stringHash(plot.id), sample: sample, time: time, wind: wind, tier: tier)
                }
            }
            halls.forEach { recordMass($0) }
            if type == .courtyard {
                let anchor = IsoProjection.project(Self.civicFountainCenter.x, Self.civicFountainCenter.y)
                drawRuinStamp(context: &ctx, key: "prop.fountain.dry", at: anchor, sample: sample) {
                    CityVoxelProps.fountain(frame: 0, waterOn: false)
                }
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
                operation(hall)
                shell(annex, flatLid: true)
                for vent in Self.annexVents {
                    civicBox(context: &ctx, x: vent.x - 0.35, y: vent.y - 0.35, w: 0.7, d: 0.7, bottom: annex.roofH,
                             top: annex.roofH + 0.5, token: DistrictStyle.Civic.roofZinc, sample: sample, lighting: lighting)
                }
                operation(annex)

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
                    operation(shed)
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
                operation(back)
                shell(left, flatLid: true)
                operation(left)
                drawCivicFountain(context: &ctx, sample: sample, band: band, time: time, cpuLoad: cpuLoad,
                                  heroOffset: CGPoint(x: dx, y: dy), slabZ: slabZ)
                for t in plot.trees where t.y < plot.y + 12 { tree(t, formal: false) }
                shell(right, flatLid: true)
                operation(right)
            }
            for t in plot.trees where t.y >= plot.y + 12 { tree(t, formal: true) }
        }
        if ruined {
            drawVoxelCivicSilo(context: &ctx, plot: plot, sample: sample, shadow: false)
            if decay == .maintained, band != .province, telemetry?[plot.id]?.isOwn == true, tier?.dark != true {
                let pivot = CityVoxelCivic.siloPivot(type)
                let roof = CityWorldAnchor(x: pivot.x, y: pivot.y, z: type.silo.roofH - 0.12)
                drawOwnPennant(context: &ctx, plot: plot, roof: roof, stalled: false)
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
                                   time: TimeInterval, cpuLoad: Double, heroOffset: CGPoint, slabZ: CGFloat) {
        let load = min(1, max(0, cpuLoad))
        guard load > 0 else {
            drawRuinStamp(context: &context, key: "prop.fountain.dry",
                          at: IsoProjection.project(Self.civicFountainCenter.x, Self.civicFountainCenter.y), sample: sample) {
                CityVoxelProps.fountain(frame: 0, waterOn: false)
            }
            return
        }
        let speed = 0.35 + 2.15 * load
        let pressure = Int((load * 2).rounded())
        let center = Self.civicFountainCenter
        let anchor = IsoProjection.project(center.x, center.y)
        let light = sample.night > 0.2 ? 0.5 : 0
        if voxelFrame != nil {
            let frame = Self.fountainFrame(date: Date(timeIntervalSinceReferenceDate: time), speed: speed, phase: 0,
                                           reduceMotion: reduceMotion)
            CitySpriteAtlas.withHeroLightOriginOffset(heroOffset, worldZ: slabZ) {
                drawVoxelFountain(context: &context, at: anchor, surfaceZ: 0, frame: frame,
                                  sample: sample, pressure: pressure)
            }
            return
        }
        if renderStyle == .sprites {
            if band != .province,
               spriteAtlas.drawAnySprite(key: "prop.fountain.anim", context: &context, at: anchor,
                                         time: time, speedMultiplier: speed, reduceMotion: reduceMotion, sample: sample, litFraction: light) {
                return
            }
            if spriteAtlas.drawStaticSprite(key: "prop.fountain", context: &context, at: anchor, sample: sample, litFraction: light) {
                return
            }
        }
        drawFountainBasin(context: &context, center: center, baseZ: 0, sample: sample, time: time * speed, pressure: load)
    }

    func drawFountainBasin(context: inout GraphicsContext, center: CGPoint, baseZ: CGFloat,
                           sample: CityPalette.Sample, time: TimeInterval, pressure: Double = 1) {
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
            let arc = IsoProjection.project(x + u * diameter * 0.16, y + v * diameter * 0.16,
                                            baseZ + fountain.height * (0.6 + 0.4 * pressure))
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
            return // Drawn by the shared voxel ruin even in sprite mode.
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
        let wilted = ruinTier(for: plot)?.dark == true
        let tokens = wilted ? [RGB(r: 127, g: 103, b: 66), RGB(r: 154, g: 136, b: 83), RGB(r: 109, g: 102, b: 68)]
            : [CalmCityStyle.coral, CalmCityStyle.marigold, CalmCityStyle.blossom]
        for index in 0..<6 {
            let hash = UInt(bitPattern: Self.byteHash("\(plot.id)-flower-\(index)"))
            let fx = plot.x + 0.8 + CGFloat(hash % 997) / 997 * (plot.w - 1.6)
            let fy = plot.y + plot.d - 0.55 - CGFloat((hash >> 10) % 97) / 97 * 0.5
            let p = IsoProjection.project(fx, fy, CityScale.plotSlabHeight + 0.04)
            let color = tokens[Int(hash % 3)]
            context.fill(
                Path(ellipseIn: CGRect(x: p.x - 0.8, y: p.y - (wilted ? 0.4 : 0.8), width: 1.6,
                                       height: wilted ? 0.8 : 1.6)),
                with: .color(nightified(color, sample: sample, attenuation: 0.6))
            )
        }
    }

    /// The vector fallback reads the same aperture positions and switches as
    /// the native raster. Its context is already translated above the slab.
    private func drawPavilionWindows(context: inout GraphicsContext, plot: CityPlot, plan: BuildingPlan,
                                     sample: CityPalette.Sample) {
        let warm = Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.45 + 0.55 * sample.night)
        let state = CalmCityStyle.buildingState(for: plot)
        let stalled = telemetry?[plot.id]?.isStalled == true
        let cool = Self.mixed(CalmCityStyle.paper, CalmCityStyle.water, stalled ? 0.21 : 0.45)
        let mask = RoomEmissionMask(plan: plan, occupied: occupiedRooms, powered: !power.brownout(plot.id),
                                    light: .init(darkness: sample.night))
        var warmCells = Path(), coolCells = Path()
        for socket in plan.apertures {
            let p = socket.anchor
            let center = IsoProjection.project(p.x, p.y, p.z - CityScale.plotSlabHeight)
            if mask.contains(socket.room.index + 1) {
                Self.addFacadeCell(&warmCells, center: center, halfW: 0.72, halfH: 0.95, sideFace: socket.side)
            } else {
                Self.addFacadeCell(&coolCells, center: center, halfW: 0.72, halfH: 0.95, sideFace: socket.side)
            }
        }
        context.fill(warmCells, with: .color(warm.color.opacity(0.95)))
        let coolOpacity = state == .unknown ? 0.15 : stalled ? 0.24 : 0.55
        context.fill(coolCells, with: .color(nightified(cool, sample: sample, attenuation: 0.6).opacity(coolOpacity)))
    }

    private func drawBuildingLightPools(
        context: inout GraphicsContext,
        pavilions: [BuildingSpec],
        plot: CityPlot,
        lighting: CityLighting.Sample,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
        guard band != .province, ruinTier(for: plot) == nil, !power.brownout(plot.id),
              telemetry?[plot.id]?.isStalled != true, plot.mode == .lit || plot.mode == .half else { return }
        let detailScale = band == .street ? 1.0 : 0.65
        for building in pavilions {
            let slot = pavilionSlot(for: plot, building: building)
            let occupancy = roomFraction(for: BuildingID(plotID: plot.id, slot: slot), sample: sample)
            let opacity = CityLighting.windowPoolOpacity(for: lighting, utilization: occupancy, detailScale: detailScale)
            guard opacity > 0.01 else { continue }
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
        if renderStyle == .voxel {
            drawVoxel(context: &context, key: key, at: at, surfaceZ: z, nearbyLights: false) {
                CityVoxelRuins.ribbon(phase: phase)
            }
        } else {
            drawRuinStamp(context: &context, key: key, at: at, sample: sample) { CityVoxelRuins.ribbon(phase: phase) }
        }
    }

    /// Sprite-style lots have no live voxel frame. Keep their ruined stamps on
    /// the same palette, sampling grid and shaded cache as the voxel renderer.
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
        let key = "\(plot.id):\(plot.x):\(plot.y):\(plot.w):\(plot.d):\(z):\(collapsed):\(renderStyle == .voxel)" as NSString
        if let ink = Self.fractureCache.object(forKey: key) { return ink }
        let ink = build()
        Self.fractureCache.setObject(ink, forKey: key)
        return ink
    }

    private func addFractureLine(_ path: inout Path, _ points: [CGPoint]) {
        if renderStyle == .voxel {
            CityPixelGrid.detail.addPolyline(&path, points)
        } else {
            path.addLines(points)
        }
    }

    private func addFractureFace(_ path: inout Path, _ points: [CGPoint]) {
        if renderStyle == .voxel {
            CityPixelGrid.detail.addPolygon(&path, points)
        } else {
            path.addLines(points)
            path.closeSubpath()
        }
    }

    private func paintFractureLines(_ context: inout GraphicsContext, _ path: Path, _ tint: Color, width: CGFloat) {
        if renderStyle == .voxel {
            context.fill(path, with: .color(tint))
        } else {
            context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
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
                if renderStyle == .voxel {
                    CityPixelGrid.detail.addCell(&gravel, at: point(u + 0.05, v + 0.10), cells: chip == 1 ? 2 : 1)
                } else {
                    addFractureFace(&gravel, [point(u, v), point(u + 0.14, v + 0.08), point(u + 0.10, v + 0.22), point(u - 0.06, v + 0.10)])
                }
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
            if renderStyle == .voxel {
                drawVoxel(context: &context, key: key, at: at, surfaceZ: z, nearbyLights: false, build: build)
            } else {
                drawRuinStamp(context: &context, key: key, at: at, sample: sample, build: build)
            }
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

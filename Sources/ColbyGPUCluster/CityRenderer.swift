import AppKit
import SwiftUI

@MainActor
struct CityRenderer {
    let scape: CityScape
    let staticPaths: CitySceneStaticPaths
    let reduceMotion: Bool
    /// Thread-safe sprite atlas; absent keys seamlessly fall back to procedural rendering.
    var spriteAtlas: CitySpriteAtlas = .shared
    /// Settled per-plot density stages (0...10); missing plots are baseline.
    var densityStages: [String: Int] = [:]
    let renderStyle: CityRenderStyle
    let isInteracting: Bool
    var voxelFrame: CityVoxelFrame?
    var shadowLighting: CityLighting.Sample?
    var storm = false
    var power = CityBlockPower()


    init(
        scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        reduceMotion: Bool,
        densityStages: [String: Int] = [:],
        spriteAtlas: CitySpriteAtlas = .shared,
        renderStyle: CityRenderStyle = .voxel,
        isInteracting: Bool = false
    ) {
        self.scape = scape
        self.staticPaths = staticPaths
        self.reduceMotion = reduceMotion
        self.densityStages = densityStages
        self.spriteAtlas = spriteAtlas
        self.renderStyle = renderStyle
        self.isInteracting = isInteracting
    }

    func drawLiveOverlay(
        context: inout GraphicsContext,
        size: CGSize,
        date: Date,
        sample: CityPalette.Sample,
        palette: AppPalette,
        camera: CityCamera,
        band: ZoomBand,
        frame: CityFrameState,
        refreshState: SnapshotRefreshState,
        hoverPoint: CGPoint?,
        selectedPlotID: String?,
        bubble: CityWhyBubble?,
        route: CityRoute? = nil,
        hitSink: CitySceneHitSink? = nil
    ) {
        var renderer = self
        renderer.storm = frame.mood.tier == .storm
        renderer.power = CityBlockPower(plots: scape.plots, events: frame.recentEvents, date: date,
                                        notice: CityUFOGroundNotice(ufo: frame.ufo), reduceMotion: reduceMotion)
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let flash = frame.lightningFlash(time: time, reduceMotion: reduceMotion)
        if renderStyle == .voxel {
            CityVoxelCache.shared.beginFrame()
            renderer.voxelFrame = CityVoxelFrame(sample: sample, frame: frame, time: time, flash: flash,
                                                 cameraScale: camera.scale, interacting: isInteracting)
        }
        let profile = CityFrameProfiler.start()
        CitySpriteAtlas.withHeroLighting(renderer.voxelFrame) {
            renderer.paintLiveOverlay(
                context: &context, size: size, date: date, sample: sample, palette: palette,
                camera: camera, band: band, frame: frame, refreshState: refreshState,
                hoverPoint: hoverPoint, selectedPlotID: selectedPlotID,
                bubble: bubble, route: route, hitSink: hitSink, flash: flash
            )
        }
        CityFrameProfiler.stop(.overlay, profile)
    }

    private func paintLiveOverlay(
        context: inout GraphicsContext, size: CGSize, date: Date, sample: CityPalette.Sample,
        palette: AppPalette, camera: CityCamera, band: ZoomBand, frame: CityFrameState,
        refreshState: SnapshotRefreshState, hoverPoint: CGPoint?,
        selectedPlotID: String?, bubble: CityWhyBubble?,
        route: CityRoute?, hitSink: CitySceneHitSink?, flash: Double
    ) {
        let construction = frame.construction
        var overlayContext = context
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
        let smokePhase = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let lighting = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm)
        let caster = shadowPainter(lighting)
        let lod = CityDetailLevel(scale: camera.scale, band: band)
        let vitals = frame.vitals
        let wake = frame.titanWake
        let kaiju = frame.kaiju
        let ufo = frame.ufo
        // The golem's pose is resolved once per overlay pass so the posed
        // masses, their depth bounds, and their capture phases all agree.
        // Under Reduce Motion the breath phase pins to mid-swell: the
        // data-dependent wake pose stays valid, idle oscillation stops,
        // and two captures 120s apart render the identical settled golem.
        let golemSeconds = date.timeIntervalSinceReferenceDate
        let golemBreath: CGFloat = reduceMotion ? 0.5 : CGFloat(0.5 + 0.5 * sin(golemSeconds * 0.9))
        let golemPose = Self.sleepingTitanGeometry(
            worldBounds: staticPaths.groundWorldBounds,
            wake: CGFloat(wake),
            breath: golemBreath
        )
        let mood = frame.mood
        hitSink?.beginFrame(camera: camera)
        drawWaterShimmer(context: &context, date: date, sample: sample, speedMultiplier: frame.riverTempo,
                         mood: mood, policy: frame.policy, visibleRect: plan.visibleRect, hitSink: hitSink,
                         riverAvoidance: frame.riverAvoidance, cthulhu: frame.fantasy.cthulhu)
        let chasm = worksChasmBounds()
        if let chasm {
            // The drop shadow lands on the far sky first; mist drifts over it.
            drawIslandShadows(context: &context, chasm: chasm, plan: plan, time: smokePhase, lighting: lighting)
            drawChasmMist(context: &context, chasm: chasm, visibleRect: plan.visibleRect,
                          sample: sample, travel: frame.cloudTravel)
        }
        // Layer 1: one depth-sorted pass for every vertical object. The
        // stationary world (buildings, civic islands, trees, lamps, props,
        // parked cars, golem masses) joins the live actors here, so nothing
        // is clipped, skipped or punched: nearer objects paint later.
        var queue = CityLiveQueue()
        // One cluster mood drives weather, node FX, wind and walkers.
        let fxTime = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let windSpeed = (0.55 + 2.0 * vitals.allocationFraction) * mood.windSpeedMultiplier
        let bounds = staticPaths.groundWorldBounds
        drawCampgroundClearings(context: &context, plan: plan, chasm: chasm, sample: sample,
                                tentCount: frame.campground.tentCount)
        drawMoodGround(context: &context, mood: mood, policy: frame.policy, plan: plan, sample: sample, time: fxTime)
        if let voxelFrame {
            let lightsStart = CityFrameProfiler.start()
            gatherLights(into: voxelFrame, plan: plan, band: band, chasm: chasm, frame: frame, date: date)
            CityFrameProfiler.stop(.lights, lightsStart)
            drawVoxelBridgeSpan(context: &context, visibleRect: plan.visibleRect)
            enqueueVoxelBridge(queue: &queue, visibleRect: plan.visibleRect, lighting: voxelFrame.lighting)
            enqueueShoreline(queue: &queue, visibleRect: plan.visibleRect, lighting: voxelFrame.lighting)
            let poolsStart = CityFrameProfiler.start()
            voxelFrame.drawPools(context: &context)
            CityFrameProfiler.stop(.lights, poolsStart)
        } else {
            drawStreetLampPools(context: &context, visibleRect: plan.visibleRect, lighting: lighting,
                                multiplier: band == .street ? 1 : band == .city ? 0.7 : 0.55,
                                stride: band == .province ? 2 : 1, chasm: chasm)
        }
        enqueueNodeMoodFX(queue: &queue, mood: mood, plan: plan, sample: sample, time: fxTime, band: band)
        enqueueAgents(queue: &queue, frames: frame.agents, plan: plan, sample: sample, date: date, policy: frame.policy)
        let staticWorldStart = CityFrameProfiler.start()
        enqueueStaticWorld(
            queue: &queue,
            ground: &context,
            plan: plan,
            sample: sample,
            lighting: lighting,
            band: band,
            chasm: chasm,
            wind: TreeWind(date: date, speed: windSpeed, gust: mood.wind),
            cpuLoadByPlotID: mood.cpuLoadByPlotID,
            golemPose: golemPose,
            hitSink: hitSink
        )
        CityFrameProfiler.stop(.staticWorld, staticWorldStart)
        enqueueVoxelTerrain(queue: &queue, plan: plan, lighting: lighting)
        enqueueCampgrounds(queue: &queue, plan: plan, chasm: chasm, frame: frame, sample: sample, band: band, date: date)
        enqueueFestivalLights(queue: &queue, plan: plan, frame: frame, sample: sample, band: band)
        enqueueCommuteCars(queue: &queue, plan: plan, chasm: chasm, frame: frame, sample: sample,
                           band: band, date: date, hitTesting: hitSink != nil)
        let farTrafficRadius = max(0.5, 1.0 / max(camera.scale, 0.01))
        for car in frame.vehicles.ambient {
            if isCivicRoadPoint((car.x, car.y), chasm: chasm) { continue }
            let descriptor = renderStyle == .voxel ? voxelTrafficDescriptor(car) : Self.farTrafficDescriptor(for: car)
            let point = IsoProjection.project(
                descriptor.anchor.x,
                descriptor.anchor.y,
                descriptor.anchor.z
            )
            guard plan.visibleRect
                .insetBy(dx: renderStyle == .voxel ? -16 : -farTrafficRadius,
                         dy: renderStyle == .voxel ? -16 : -farTrafficRadius)
                .contains(point)
            else { continue }
            caster.drawVehicle(context: &context, car: car, sample: sample)
            queue.enqueue(descriptor) { [self] ctx in
                var context = ctx
                drawFarTrafficSprite(
                    context: &context,
                    car: car,
                    sample: sample,
                    headlightsOn: frame.policy.vehicleHeadlightsOn,
                    radius: farTrafficRadius,
                    band: band
                )
            }
        }

        let hasAnimatedHoist = renderStyle == .sprites && spriteAtlas.hasSprite(key: "prop.hoist.anim")
        let hasWaterfallAnim = spriteAtlas.hasSprite(key: "fx.waterfall.anim")
        let hasVentAnim = renderStyle == .sprites && band != .province && spriteAtlas.hasSprite(key: "fx.vent.anim")
        let leisure = frame.policy.lawnLeisureOpacity

        for plot in plan.visiblePlots {
            // Row 1: Construction
            if !plot.isCivic, let transition = construction[plot.id] {
                // The site's box is the union of its rising shells (plus the
                // crane and crew margin), so settled towers on the same pad
                // still separate from it on a world axis.
                let rising = Self.constructionRising(plot: plot, transition: transition)
                let site = rising.reduce(CGRect.null) { union, item in
                    union.union(CGRect(
                        x: plot.x + item.building.ox, y: plot.y + item.building.oy,
                        width: item.building.bw, height: item.building.bd
                    ))
                }
                let siteRect = site.isNull ? CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d) : site
                let siteTop = CityScale.plotSlabHeight + (rising.map(\.to).max() ?? 4) + 1.4
                queue.shadows.add(on: plot.id) { [weak shadows = queue.shadows] ctx in
                    caster.drawConstruction(context: &ctx, plot: plot, transition: transition, date: date,
                                            sample: sample, lighting: lighting, band: band, shadows: shadows)
                }
                queue.enqueue(
                    CitySceneEntity(
                        id: "construction-\(plot.id)",
                        layer: .world,
                        anchor: CityWorldAnchor(x: siteRect.minX, y: siteRect.minY, z: CityScale.plotSlabHeight),
                        sortKey: IsoProjection.sortKey(x: siteRect.midX, y: siteRect.midY),
                        box: CityWorldBox(
                            x: siteRect.minX, y: siteRect.minY, w: siteRect.width, d: siteRect.height,
                            z0: CityScale.plotSlabHeight, z1: siteTop
                        ),
                        screenBounds: CityWorldBox(
                            x: siteRect.minX - 1, y: siteRect.minY - 1, w: siteRect.width + 2.6, d: siteRect.height + 2,
                            z0: 0, z1: max(siteTop, 5)
                        ).projectedBounds
                    )
                ) { [self] ctx in
                    var context = ctx
                    drawConstruction(
                        context: &context,
                        plot: plot,
                        transition: transition,
                        date: date,
                        sample: sample,
                        lighting: lighting,
                        band: band,
                        speedMultiplier: 0.75 + 0.9 * vitals.allocationFraction
                    )
                }
            }

            // Animated GPU-core hoists for settled incomplete density pads
            if !plot.isCivic, hasAnimatedHoist {
                let stage = densityStage(for: plot)
                let pavilions = visiblePavilions(for: plot)
                for (bIdx, building) in pavilions.enumerated() {
                    let tierCount = max(1, building.tiers.count)
                    let visibleTiers = CityDensity.visibleTierCount(
                        revealStage: building.revealStage,
                        tierCount: tierCount,
                        stage: stage
                    )
                    guard visibleTiers < tierCount else { continue }
                    let bx = plot.x + building.ox + building.bw / 2
                    let by = plot.y + building.oy + building.bd / 2
                    let hoistPt = IsoProjection.project(bx, by, CityScale.plotSlabHeight)
                    guard plan.visibleRect.insetBy(dx: -24, dy: -24).contains(hoistPt) else { continue }
                    let hoistScale = max(0.35, (building.bw + building.bd) / 10.0)
                    let hoistPhase = Double(abs(Self.byteHash("\(plot.id)-hoist-\(bIdx)")) % 29) * 0.22
                    let hoistSpeed = 0.75 + 0.9 * vitals.allocationFraction
                    queue.enqueue(
                        CitySceneEntity(
                            id: "pad-hoist-\(plot.id)-\(bIdx)",
                            layer: .world,
                            anchor: CityWorldAnchor(x: bx, y: by, z: CityScale.plotSlabHeight),
                            sortKey: IsoProjection.sortKey(x: bx, y: by),
                            box: CityWorldBox(
                                x: plot.x + building.ox, y: plot.y + building.oy,
                                w: building.bw, d: building.bd,
                                z0: CityScale.plotSlabHeight, z1: CityScale.plotSlabHeight + 3.5
                            ),
                            screenBounds: CGRect(x: hoistPt.x - 18, y: hoistPt.y - 34, width: 36, height: 38),
                            projectedVisualBounds: spriteAtlas.projectedSpriteBounds(key: "prop.hoist.anim", at: hoistPt, scaleMultiplier: hoistScale),
                            hitTarget: .plot(plot.id)
                        )
                    ) { [self] ctx in
                        var context = ctx
                        _ = spriteAtlas.drawAnySprite(
                            key: "prop.hoist.anim",
                            context: &context,
                            at: hoistPt,
                            time: date.timeIntervalSinceReferenceDate,
                            phaseOffset: hoistPhase,
                            speedMultiplier: hoistSpeed,
                            reduceMotion: reduceMotion,
                            sample: sample,
                            litFraction: sample.night > 0.2 ? 0.9 : 0.45,
                            scaleMultiplier: hoistScale
                        )
                    }
                }
            }

            // Animated rooftop/pad compute exhaust vents on allocated GPU plots (anchored to a completed building)
            if hasVentAnim, !plot.isCivic, CalmCityStyle.buildingState(for: plot) == .allocated,
               let primary = completedChimneyHost(for: plot) {
                let candidateA = CGPoint(
                    x: min(plot.x + plot.w - 1.1, plot.x + primary.ox + primary.bw + 0.45),
                    y: min(plot.y + plot.d - 1.1, max(plot.y + 1.1, plot.y + primary.oy + primary.bd * 0.68))
                )
                let otherBuildings = plot.buildings.filter { $0 != primary }.map {
                    CGRect(x: plot.x + $0.ox - 0.3, y: plot.y + $0.oy - 0.3, width: $0.bw + 0.6, height: $0.bd + 0.6)
                }
                let vx: CGFloat
                let vy: CGFloat
                if !otherBuildings.contains(where: { $0.contains(candidateA) }) {
                    vx = candidateA.x
                    vy = candidateA.y
                } else {
                    vx = min(plot.x + plot.w - 1.0, plot.x + primary.ox + primary.bw * 0.78)
                    vy = min(plot.y + plot.d - 0.85, plot.y + primary.oy + primary.bd + 0.35)
                }
                let ventZ = CityScale.plotSlabHeight + 0.02
                let ventPt = IsoProjection.project(vx, vy, ventZ)
                if plan.visibleRect.insetBy(dx: -24, dy: -24).contains(ventPt) {
                    let telemetryUtil = (mood.nodesByPlotID[plot.id]?.utilization ?? 0) * 100
                    let utilFrac = telemetryUtil > 0
                        ? min(1.0, max(0.0, telemetryUtil / 100.0))
                        : CityWindows.runningJobPressure(for: plot.node)
                    let ventSpeed = 0.5 + 2.2 * utilFrac
                    let ventPhase = Double(abs(Self.byteHash("\(plot.id)-vent")) % 23) * 0.25
                    let heavyArc = utilFrac > 0.70 || (plot.mode == .lit && utilFrac > 0.55)
                    queue.enqueue(
                        CitySceneEntity(
                            id: "compute-vent-\(plot.id)",
                            layer: .world,
                            anchor: CityWorldAnchor(x: vx, y: vy, z: ventZ),
                            sortKey: IsoProjection.sortKey(x: vx, y: vy) + 0.04,
                            box: .around(x: vx, y: vy, radius: 0.3, z0: ventZ, z1: ventZ + 1.88),
                            screenBounds: CGRect(x: ventPt.x - 10, y: ventPt.y - 26, width: 20, height: 28)
                        )
                    ) { [self] ctx in
                        var context = ctx
                        _ = spriteAtlas.drawAnySprite(
                            key: "fx.vent.anim",
                            context: &context,
                            at: ventPt,
                            time: date.timeIntervalSinceReferenceDate,
                            phaseOffset: ventPhase,
                            speedMultiplier: ventSpeed,
                            reduceMotion: reduceMotion,
                            sample: sample,
                            litFraction: max(0.30, utilFrac),
                            scaleMultiplier: 0.85
                        )
                        if heavyArc {
                            let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                            for arcIdx in 0..<3 {
                                let flicker = reduceMotion ? 0.85 : (0.5 + 0.5 * sin(t * (9.0 + Double(arcIdx) * 3.1) + ventPhase + Double(arcIdx)))
                                guard flicker > 0.35 else { continue }
                                let ax = ventPt.x + CGFloat((arcIdx - 1) * 4) + CGFloat(sin(t * 14.0 + Double(arcIdx))) * 1.5
                                let ay = ventPt.y - 8.5 - CGFloat(arcIdx % 2) * 2.5
                                context.fill(
                                    Path(CGRect(x: ax - 0.8, y: ay - 0.8, width: 1.6, height: 1.6)),
                                    with: .color(Color(red: 1.0, green: 0.86, blue: 0.32).opacity(0.9 * flicker))
                                )
                            }
                            let sparkSlot = !reduceMotion && ((Int(floor(t / 4.0)) + abs(Self.byteHash(plot.id))) % 4 == 0)
                            if sparkSlot {
                                drawEmoteBubble(
                                    key: "emote.spark",
                                    context: &context,
                                    at: ventPt,
                                    aboveWorldHeight: 1.5,
                                    date: date,
                                    sample: sample,
                                    scaleMultiplier: 0.85,
                                    phaseSeed: ventPhase
                                )
                            }
                        }
                    }
                }
            }
            
            
            if plot.isCivic {
                let islandKey = civicIslandSpriteKey(for: plot)
                let floatZ: CGFloat = islandKey != nil ? liveCivicIslandFloatZ(for: plot, time: fxTime) : 0
                enqueueCivicMachinery(
                    queue: &queue,
                    plot: plot,
                    phase: smokePhase,
                    sample: sample,
                    floatZ: floatZ,
                    onFloatingIsland: islandKey != nil
                )
                if let islandKey {
                    let midX = plot.x + plot.w / 2
                    let midY = plot.y + plot.d / 2
                    let islandEntry = spriteAtlas.entry(forKey: islandKey)
                    let scaleMult = islandEntry?.footprintWidth.map {
                        $0 > 0 ? (plot.w + plot.d) / CGFloat($0) : 1
                    } ?? 1
                    let islandW = CGFloat(islandEntry?.worldWidth ?? 27.5) * IsoProjection.s * scaleMult
                    let aspect = CGFloat(islandEntry?.pixelHeight ?? 503) / CGFloat(max(1, islandEntry?.pixelWidth ?? 616))
                    let islandH = islandW * aspect
                    let anchorPt = IsoProjection.project(midX, midY, floatZ)

                    if islandKey == "island.assembly", hasWaterfallAnim {
                        // The painted island's waterfall socket is inset. The
                        // generated slab instead drops at its near-facing rim.
                        let wfPt = renderStyle == .voxel
                            ? IsoProjection.project(plot.x + plot.w, plot.y + 0.42 * plot.d,
                                                    floatZ + CivicArchetype.slabHeight)
                            : CGPoint(x: anchorPt.x + 0.293 * islandW, y: anchorPt.y + 0.125 * islandH)
                        if plan.visibleRect.insetBy(dx: -24, dy: -24).contains(wfPt) {
                            let wfSpeed = 1.0 + 0.35 * Double(plot.cpuBucket ?? 0)
                            let wfPhase = Double(abs(Self.byteHash("\(plot.id)-wf")) % 19) * 0.2
                            queue.enqueue(
                                CitySceneEntity(
                                    id: "island-waterfall-\(plot.id)",
                                    layer: .world,
                                    anchor: CityWorldAnchor(x: plot.x + plot.w, y: plot.y + plot.d, z: floatZ),
                                    sortKey: IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d) + 0.02,
                                    box: Self.islandFrontBox(plot: plot, floatZ: floatZ),
                                    screenBounds: CGRect(x: wfPt.x - 14, y: wfPt.y - 8, width: 28, height: 46)
                                )
                            ) { [self] ctx in
                                var context = ctx
                                _ = spriteAtlas.drawAnySprite(
                                    key: "fx.waterfall.anim",
                                    context: &context,
                                    at: wfPt,
                                    time: date.timeIntervalSinceReferenceDate,
                                    phaseOffset: wfPhase,
                                    speedMultiplier: wfSpeed,
                                    reduceMotion: reduceMotion,
                                    sample: sample,
                                    litFraction: 0.0,
                                    scaleMultiplier: scaleMult * 0.95
                                )
                            }
                        }
                    }

                    if band != .province, hasWaterfallAnim,
                       (plot.cpuBucket ?? 0) > 0,
                       islandKey == "island.ood" || islandKey == "island.courtyard" {
                        let runePt = CGPoint(x: anchorPt.x, y: anchorPt.y + 0.20 * islandH)
                        if plan.visibleRect.insetBy(dx: -24, dy: -24).contains(runePt) {
                            queue.enqueue(
                                CitySceneEntity(
                                    id: "island-rune-\(plot.id)",
                                    layer: .world,
                                    anchor: CityWorldAnchor(x: plot.x + plot.w, y: plot.y + plot.d, z: floatZ),
                                    sortKey: IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d) + 0.03,
                                    box: Self.islandFrontBox(plot: plot, floatZ: floatZ),
                                    screenBounds: CGRect(x: runePt.x - 6, y: runePt.y - 4, width: 12, height: 10)
                                )
                            ) { [self] ctx in
                                let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                                let pulse = reduceMotion ? 0.75 : (0.45 + 0.55 * sin(t * 2.8 + Double(abs(Self.byteHash(plot.id)) % 13)))
                                let glow = Color(red: 1.0, green: 0.78, blue: 0.28).opacity(0.85 * pulse)
                                for (dx, dy) in [(-4.0, -2.0), (4.0, 1.0), (0.0, 4.5)] as [(CGFloat, CGFloat)] {
                                    ctx.fill(
                                        Path(CGRect(x: runePt.x + dx - 0.8, y: runePt.y + dy - 0.8, width: 1.6, height: 1.6)),
                                        with: .color(glow)
                                    )
                                }
                            }
                        }
                    }
                }
            } else if renderStyle == .sprites, plot.mode == .lit || plot.mode == .half,
               UInt(bitPattern: Self.byteHash("\(plot.id)-smokes")) % 2 == 0,
               let building = completedChimneyHost(for: plot) {
                let height = min(building.h, Self.maxBuildingWorldHeight)
                let crown = Self.crownHeight(for: building, tallest: building, district: CityAtlasLayout.kind(for: plot.node))
                let sx = plot.x + building.ox + building.bw * 0.28
                let sy = plot.y + building.oy + building.bd * 0.30
                enqueueSmoke(queue: &queue, id: plot.id, x: sx, y: sy, z: height + crown + 1.35,
                             period: 1 / (0.22 * 3), phase: smokePhase, sample: sample)
            }
            
            // Row 5: Activities
            if !plot.isCivic, plot.mode != .closed, let scene = staticPaths.placement.activities[plot.id],
               Self.dynamicActorOpacity(lod: lod) * leisure > 0 {
                let activityID = "activity-\(plot.id)"
                let hasCorgi = scene.kind == .picnic || scene.kind == .dogWalk
                let target: CityHitTarget = hasCorgi ? .picnic(plot.id) : .activity(scene.kind)
                let corgiJoyful = frame.corgiLeapingPlotIDs.contains(plot.id)
                let clicked = !hasCorgi && bubble?.entityID == activityID && bubble.map {
                    CityBubbleTiming.opacity(shownAt: $0.shownAt, now: date) > 0
                } == true
                queue.shadows.add(on: scene.z >= CityWhimsy.plotSlabHeight ? plot.id : nil) { ctx in
                    caster.drawActivities(context: &ctx, plot: plot, scene: scene, date: date, sample: sample,
                                          band: band, lod: lod, windAllocation: vitals.allocationFraction,
                                          corgiJoyful: corgiJoyful, clicked: clicked, hoverPoint: hoverPoint,
                                          camera: camera, leisure: leisure)
                }
                let hitBounds = hitSink != nil
                    ? activityHitBounds(scene: scene, plotID: plot.id, time: fxTime, corgiJoyful: corgiJoyful,
                                        windAllocation: vitals.allocationFraction)
                    : nil
                let extent = scene.kind.extent
                queue.enqueue(
                    CitySceneEntity(
                        id: activityID,
                        layer: .world,
                        anchor: CityWorldAnchor(x: scene.x, y: scene.y, z: scene.z + 0.05),
                        sortKey: IsoProjection.sortKey(x: scene.x, y: scene.y),
                        box: CityWorldBox(x: scene.x + extent.minX, y: scene.y + extent.minY,
                                          w: extent.width, d: extent.height, z0: scene.z, z1: scene.z + 1.6),
                        projectedVisualBounds: hitBounds,
                        hitTarget: hitBounds.map { _ in target },
                        minimumHitRadius: 4
                    )
                ) { [self] ctx in
                    var context = ctx
                    drawActivities(
                        context: &context,
                        plot: plot,
                        scene: scene,
                        date: date,
                        sample: sample,
                        band: band,
                        lod: lod,
                        windAllocation: vitals.allocationFraction,
                        corgiJoyful: corgiJoyful,
                        clicked: clicked,
                        hoverPoint: hoverPoint,
                        camera: camera,
                        leisure: leisure
                    )
                }
            }
            if !frame.policy.wet, !plot.isCivic, sample.night > 0.3, plot.node.jobs.isEmpty,
               plot.node.totalGPUCount > 0,
               plot.node.freeGPUCount == plot.node.totalGPUCount {
                let anchor = (x: plot.x + plot.w / 2, y: plot.y + plot.d / 2)
                let flies = CityWhimsy.fireflies(
                    plotID: plot.id,
                    anchor: anchor,
                    count: 2,
                    date: date,
                    reduceMotion: reduceMotion
                )
                for (i, fly) in flies.enumerated() {
                    let point = IsoProjection.project(fly.x, fly.y, fly.z)
                    let radius = 3 * CityWeatherFX.fxTexel
                    let spriteBounds = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
                    queue.enqueue(
                        CitySceneEntity(
                            id: "firefly-\(plot.id)-\(i)",
                            layer: .world,
                            anchor: CityWorldAnchor(x: fly.x, y: fly.y, z: fly.z),
                            sortKey: IsoProjection.sortKey(x: fly.x, y: fly.y),
                            screenBounds: spriteBounds
                        )
                    ) { ctx in
                        CityWeatherFX.drawFirefly(context: &ctx, at: point, tint: fly.tint.color, alpha: fly.opacity)
                    }
                }
            }
            
            
            // Row 17: Searchlight
            if !plot.isCivic, band != .province,
               plot.mode == .lit, GPUTier(rawValue: plot.node.profile) == .h200,
               let tallest = eraHost(for: plot),
               let angle = CityWhimsy.searchlightAngle(plotID: plot.id, date: date) {
                let voxel = voxelFrame != nil
                let tallestIndex = plot.buildings.firstIndex(of: tallest) ?? 0
                let roof = voxel ? CityVoxelBuildings.roofAnchor(plot: plot, building: tallest) : CityWorldAnchor(
                    x: plot.x + tallest.ox + tallest.bw / 2,
                    y: plot.y + tallest.oy + tallest.bd / 2,
                    z: tallest.h + 0.3
                )
                queue.enqueue(
                    CitySceneEntity(
                        id: "searchlight-\(plot.id)",
                        layer: .aerial,
                        anchor: roof,
                        sortKey: IsoProjection.sortKey(x: roof.x, y: roof.y),
                        screenBounds: nil
                    )
                ) { [self] ctx in
                    var context = ctx
                    drawSearchlight(
                        context: &context,
                        roof: roof,
                        angle: angle,
                        visibleRect: plan.visibleRect,
                        cameraScale: camera.scale,
                        sample: sample,
                        hideProjectorBox: voxel || buildingSpriteKey(for: plot, buildingIndex: tallestIndex) != nil
                    )
                }
            }

            // Cluster-reactive living world touches: thermal load sparks,
            // own-job lantern/blossom motes, and lease courier patrols.
            let hasOwnJob = mood.nodesByPlotID[plot.id]?.hasOwnJob == true
            if !plot.isCivic {
                let plotState = CalmCityStyle.buildingState(for: plot)
                let telemetryUtil = (mood.nodesByPlotID[plot.id]?.utilization ?? 0) * 100
                if plotState == .allocated && (vitals.allocationFraction > 0.35 || telemetryUtil > 60) {
                    let sparkCount = telemetryUtil > 85 ? 6 : 4
                    let tallest = plot.buildings.max(by: { $0.h < $1.h })
                    let anchorX = plot.x + (tallest.map { $0.ox + $0.bw * 0.5 } ?? plot.w * 0.5)
                    let anchorY = plot.y + (tallest.map { $0.oy + $0.bd * 0.5 } ?? plot.d * 0.5)
                    let baseZ = min((tallest?.h ?? 4.0) * 0.65, Self.maxBuildingWorldHeight * 0.65)
                    queue.enqueue(
                        CitySceneEntity(
                            id: "thermal-motes-\(plot.id)",
                            layer: .aerial,
                            anchor: CityWorldAnchor(x: anchorX, y: anchorY, z: baseZ),
                            sortKey: IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d) + 0.05,
                            screenBounds: nil
                        )
                    ) { [self] ctx in
                        let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                        let pixelSize: CGFloat = 1.5
                        for i in 0..<sparkCount {
                            let h = UInt(bitPattern: Self.byteHash("thermal-\(plot.id)-\(i)"))
                            let frac = reduceMotion
                                ? Double((h >> 4) % 100) / 100.0
                                : ((t * (0.45 + Double(h % 13) * 0.03) + Double(h % 97) / 97.0)).truncatingRemainder(dividingBy: 1.0)
                            let ox = CGFloat(Double((h >> 8) % 100) / 100.0 - 0.5) * plot.w * 0.45
                            let oy = CGFloat(Double((h >> 16) % 100) / 100.0 - 0.5) * plot.d * 0.45
                            let driftX = CGFloat(sin(frac * .pi * 2 + Double(i))) * 0.35
                            let z = baseZ + CGFloat(frac) * 3.6
                            let p = IsoProjection.project(anchorX + ox + driftX, anchorY + oy, z)
                            let fade = sin(min(1, max(0, frac)) * .pi)
                            let sparkColor = (i % 2 == 0)
                                ? Color(red: 1.0, green: 0.74, blue: 0.24)
                                : Color(red: 1.0, green: 0.88, blue: 0.46)
                            ctx.fill(
                                Path(CGRect(x: p.x - pixelSize * 0.5, y: p.y - pixelSize * 0.5, width: pixelSize, height: pixelSize)),
                                with: .color(sparkColor.opacity(0.75 * fade))
                            )
                        }
                    }
                }

            }

            if hasOwnJob {
                let midX = plot.x + plot.w * 0.5
                let midY = plot.y + plot.d * 0.5
                let radiusX = max(2.2, plot.w * 0.38)
                let radiusY = max(2.0, plot.d * 0.38)
                queue.enqueue(
                    CitySceneEntity(
                        id: "own-job-motes-\(plot.id)",
                        layer: .aerial,
                        anchor: CityWorldAnchor(x: midX, y: midY, z: 2.0),
                        sortKey: IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d) + 0.12,
                        screenBounds: nil
                    )
                ) { [self] ctx in
                    let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                    let pixelSize: CGFloat = 1.5
                    let isNight = sample.night > 0.25
                    for i in 0..<5 {
                        let angle = t * (isNight ? 0.65 : 0.45) + Double(i) * (Double.pi * 2.0 / 5.0)
                        let mx = midX + CGFloat(cos(angle)) * radiusX
                        let my = midY + CGFloat(sin(angle)) * radiusY
                        let mz: CGFloat = 1.6 + CGFloat(0.9 + 0.7 * sin(t * 1.4 + Double(i) * 1.1))
                        let p = IsoProjection.project(mx, my, mz)
                        let pulse = reduceMotion ? 0.85 : (0.55 + 0.45 * sin(t * 2.6 + Double(i) * 1.7))
                        if isNight {
                            let gold = Color(red: 1.0, green: 0.84, blue: 0.30)
                            ctx.fill(
                                Path(CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3.0, height: 3.0)),
                                with: .color(gold.opacity(0.24 * pulse))
                            )
                            ctx.fill(
                                Path(CGRect(x: p.x - pixelSize * 0.5, y: p.y - pixelSize * 0.5, width: pixelSize, height: pixelSize)),
                                with: .color(gold.opacity(0.92 * pulse))
                            )
                        } else {
                            let blossom = (i % 2 == 0)
                                ? Color(red: 0.99, green: 0.82, blue: 0.87)
                                : Color(red: 1.0, green: 0.94, blue: 0.95)
                            ctx.fill(
                                Path(CGRect(x: p.x - pixelSize * 0.5, y: p.y - pixelSize * 0.5, width: pixelSize, height: pixelSize)),
                                with: .color(blossom.opacity(0.88 * pulse))
                            )
                        }
                    }
                }
            }
            
            // Job exit FX share this overlay in voxel and sprite modes.
            if band != .province {
                let hazard = frame.hazardSighsByPlot[plot.id]
                let gentle = frame.gentlePuffsByPlot[plot.id]
                if let progress = CityWorldSimulation.eventProgress(
                    since: hazard, duration: CityWorldSimulation.exitPuffDuration, at: date
                ) {
                    enqueueExitPuff(plot: plot, progress: progress, hazard: true, reduceMotion: reduceMotion, queue: &queue)
                }
                if let progress = CityWorldSimulation.eventProgress(
                    since: gentle, duration: CityWorldSimulation.exitPuffDuration, at: date
                ) {
                    enqueueExitPuff(plot: plot, progress: progress, hazard: false, reduceMotion: reduceMotion, queue: &queue)
                }
            }
            if band != .province, let launch = frame.celebrationsByPlot[plot.id] {
                let fireworkScale = plan.lifeScale.fireworkRadius
                for (sparkIndex, spark) in CityWhimsy.fireworkParticles(
                    plotID: plot.id,
                    plotOrigin: CGPoint(x: plot.x, y: plot.y),
                    sinceLaunch: date.timeIntervalSince(launch),
                    reduceMotion: reduceMotion
                ).enumerated() {
                    queue.enqueue(
                        CitySceneEntity(
                            id: "firework-\(plot.id)-\(sparkIndex)",
                            layer: .aerial,
                            anchor: CityWorldAnchor(x: spark.x, y: spark.y, z: spark.z),
                            sortKey: IsoProjection.sortKey(x: spark.x, y: spark.y),
                            screenBounds: nil
                        )
                    ) { ctx in
                        let context = ctx
                        let point = IsoProjection.project(spark.x, spark.y, spark.z)
                        let radius = spark.radius * fireworkScale
                        context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)), with: .color(spark.tint.color))
                    }
                }
            }
        }
        
        // Row 11: Shopper Bustle - per-actor/table/cart extraction
        let actorOpacity = Self.dynamicActorOpacity(lod: lod)
        if actorOpacity > 0 {
            let shops = scape.plots
                .filter { $0.mode == .lit || $0.mode == .half }
                .flatMap(\.shops)
            for (shopIndex, shop) in shops.enumerated() where shop.kind == .cafe {
                // The same seating occupancy registers as `.fixture`.
                let seating = CityPlacementResolver.cafeSeating(for: shop)
                let tableWorld = (x: seating.table.x, y: seating.table.y)
                // Cafés front buildings on the plot slab; seat everyone on it.
                let baseZ = scape.groundZ(x: tableWorld.x, y: tableWorld.y)
                let voxelCafe = voxelFrame != nil
                let tableHeight = voxelCafe ? CityScale.Prop.bistroTable.height : 0.45
                let tableBox = CityWorldBox.around(x: tableWorld.x, y: tableWorld.y, radius: CityPlacementResolver.cafeTableHalf, z0: baseZ, z1: baseZ + tableHeight)
                let tableProjected = IsoProjection.project(tableWorld.x, tableWorld.y, baseZ + 0.15)
                guard plan.visibleRect.insetBy(dx: -16, dy: -24).contains(tableProjected) else { continue }
                let receiverID = receiver(x: tableWorld.x, y: tableWorld.y, z: baseZ, plan: plan)
                let tableFoot = IsoProjection.project(tableWorld.x, tableWorld.y, baseZ)
                let candleLit = sample.night >= CityRenderer.cafeCandleNight
                queue.shadows.add(on: receiverID) { ctx in
                    if voxelCafe {
                        var shadow = ctx
                        shadow.opacity *= actorOpacity
                        caster.drawVoxel(context: &shadow, key: "prop.bistro.table", at: tableFoot, surfaceZ: baseZ) {
                            CityVoxelProps.bistroTable()
                        }
                    } else {
                        Self.roundShadow(in: &ctx, at: tableFoot,
                                         radius: 0.32, height: 0.35, lighting: lighting, opacity: actorOpacity)
                    }
                }
                queue.enqueue(
                    CitySceneEntity(
                        id: "cafe-table-\(shopIndex)",
                        layer: .world,
                        anchor: CityWorldAnchor(x: tableWorld.x, y: tableWorld.y, z: baseZ),
                        sortKey: IsoProjection.sortKey(x: tableWorld.x, y: tableWorld.y),
                        box: tableBox,
                        screenBounds: tableBox.projectedBounds
                    )
                ) { [self] ctx in
                    var context = ctx
                    context.opacity *= actorOpacity
                    if voxelCafe {
                        drawVoxel(context: &context, key: candleLit ? "prop.bistro.table.lit" : "prop.bistro.table",
                                  at: tableFoot, surfaceZ: baseZ) {
                            CityVoxelProps.bistroTable(candle: candleLit ? 230 : 0)
                        }
                        return
                    }
                    context.fill(Path(ellipseIn: CGRect(x: tableProjected.x - 1.5, y: tableProjected.y - 1.0, width: 3, height: 1.5)), with: .color(nightified(RGB(r: 89, g: 56, b: 33), sample: sample)))
                }
                // Chairs stay in place while their patrons fade or go indoors.
                let patronOpacity = actorOpacity * frame.policy.cafePatronOpacity
                let patronCount = patronOpacity > 0 ? Self.dynamicActorCount(fullCount: 2, lod: lod) : 0
                let tNow = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
                for (seat, patronPoint) in seating.patrons.enumerated() {
                    let seated = seat < patronCount
                    guard seated || voxelCafe else { continue }
                    let side: CGFloat = seat == 0 ? -1 : 1
                    let patronWorld = (x: patronPoint.x, y: patronPoint.y)
                    let patronFoot = IsoProjection.project(patronWorld.x, patronWorld.y, baseZ)
                    let patronDepth = blobDepth(x: patronWorld.x, y: patronWorld.y, z: baseZ, foot: patronFoot)
                    let screenP = camera.apply(patronFoot)
                    let nearPointer = seated && (hoverPoint.map { hypot($0.x - screenP.x, $0.y - screenP.y) <= 24.0 } ?? false)
                    let toTable = CGSize(width: tableProjected.x - patronFoot.x, height: tableProjected.y - patronFoot.y)
                    let heading = nearPointer
                        ? CGSize(width: (hoverPoint?.x ?? screenP.x) - screenP.x, height: 0)
                        : toTable
                    let key = "cafe-patron-\(shopIndex)-\(side)"
                    let chairAngle = CityVoxelActors.angle(projected: toTable)
                    // A chair back behind a patron facing the camera is farther than them.
                    let backFirst = (tableWorld.x - patronWorld.x) + (tableWorld.y - patronWorld.y) > 0
                    if voxelCafe {
                        queue.shadows.add(on: receiverID) { ctx in
                            var shadow = ctx
                            shadow.opacity *= actorOpacity
                            caster.drawVoxel(context: &shadow, key: "prop.bistro.chair.seat", at: patronFoot,
                                             angle: chairAngle, surfaceZ: baseZ) { CityVoxelProps.bistroChairSeat() }
                            caster.drawVoxel(context: &shadow, key: "prop.bistro.chair.back", at: patronFoot,
                                             angle: chairAngle, surfaceZ: baseZ) { CityVoxelProps.bistroChairBack() }
                        }
                    }
                    if !seated {
                        let chairBox = CityWorldBox.around(x: patronWorld.x, y: patronWorld.y,
                                                           radius: CityPlacementResolver.cafePatronHalf,
                                                           z0: baseZ, z1: baseZ + CityScale.Prop.bistroChair.height)
                        queue.enqueue(
                            CitySceneEntity(
                                id: "cafe-chair-\(shopIndex)-\(side)",
                                layer: .world,
                                anchor: CityWorldAnchor(x: patronWorld.x, y: patronWorld.y, z: baseZ),
                                sortKey: IsoProjection.sortKey(x: patronWorld.x, y: patronWorld.y),
                                box: chairBox,
                                screenBounds: chairBox.projectedBounds
                            )
                        ) { [self] ctx in
                            var context = ctx
                            context.opacity *= actorOpacity
                            drawVoxel(context: &context, key: "prop.bistro.chair.seat", at: patronFoot,
                                      angle: chairAngle, surfaceZ: baseZ) { CityVoxelProps.bistroChairSeat() }
                            drawVoxel(context: &context, key: "prop.bistro.chair.back", at: patronFoot,
                                      angle: chairAngle, surfaceZ: baseZ) { CityVoxelProps.bistroChairBack() }
                        }
                        continue
                    }
                    queue.shadows.add(on: receiverID) { ctx in
                        caster.drawBlob(context: &ctx, at: patronFoot, key: key, heading: heading, date: date,
                                        sample: sample, surfaceZ: baseZ, opacity: patronOpacity, role: .shopper,
                                        action: nearPointer ? .cheer : .sit)
                    }
                    queue.enqueue(
                        CitySceneEntity(
                            id: "cafe-patron-\(shopIndex)-\(side)",
                            layer: .world,
                            anchor: CityWorldAnchor(x: patronWorld.x, y: patronWorld.y, z: baseZ),
                            sortKey: IsoProjection.sortKey(x: patronWorld.x, y: patronWorld.y),
                            box: patronDepth.box,
                            screenBounds: patronDepth.bounds
                        )
                    ) { [self] ctx in
                        var context = ctx
                        let periodicSlot = !reduceMotion && ((Int(floor(tNow / 4.5)) + shopIndex + (side > 0 ? 1 : 0)) % 6 == 0)
                        let emote: String? = nearPointer ? "emote.heart" : (periodicSlot ? "emote.coffee" : nil)
                        var chair = context
                        chair.opacity *= actorOpacity
                        if voxelCafe {
                            drawVoxel(context: &chair, key: "prop.bistro.chair.seat", at: patronFoot,
                                      angle: chairAngle, surfaceZ: baseZ) { CityVoxelProps.bistroChairSeat() }
                            if backFirst {
                                drawVoxel(context: &chair, key: "prop.bistro.chair.back", at: patronFoot,
                                          angle: chairAngle, surfaceZ: baseZ) { CityVoxelProps.bistroChairBack() }
                            }
                        }
                        drawBlob(
                            context: &context,
                            at: patronFoot,
                            key: key,
                            heading: heading,
                            date: date,
                            sample: sample,
                            surfaceZ: baseZ,
                            opacity: patronOpacity,
                            role: .shopper,
                            action: nearPointer ? .cheer : .sit,
                            emoteKey: emote
                        )
                        if voxelCafe, !backFirst {
                            drawVoxel(context: &chair, key: "prop.bistro.chair.back", at: patronFoot,
                                      angle: chairAngle, surfaceZ: baseZ) { CityVoxelProps.bistroChairBack() }
                        }
                    }
                }
            }
            
            enqueuePlazas(queue: &queue, plan: plan, band: band, vitals: vitals, sample: sample, date: date,
                          opacity: actorOpacity)
        }
        
        // Row 12: Commuters - per-car extraction + waiting queue crowd
        // Province waiters and the GPU-queue line are agents now; queued
        // cars still idle along the commuter lane at city and street zoom.
        if band != .province {
            let queueCull = plan.visibleRect.insetBy(dx: -32, dy: -32)
            for (index, car) in frame.vehicles.queue.enumerated() {
                guard case .queued = car.kind, queueCull.contains(IsoProjection.project(car.x, car.y)) else { continue }
                let anchor = (car.x, car.y)
                let hazard = CityVoxelVehicles.hazardIsOn(at: date, reduceMotion: reduceMotion, index: index)
                caster.drawVehicle(context: &context, car: car, sample: sample, hazardOn: hazard)
                queue.enqueue(
                    CitySceneEntity(
                        id: car.id,
                        layer: .world,
                        anchor: CityWorldAnchor(x: anchor.0, y: anchor.1, z: 0.5),
                        sortKey: IsoProjection.sortKey(x: anchor.0, y: anchor.1),
                        box: vehicleDepthBox(car),
                        projectedVisualBounds: hitSink == nil ? nil : vehicleVisualBounds(car),
                        hitTarget: .queuedCar(car.id),
                        minimumHitRadius: 4
                    )
                ) { [self] ctx in
                    var context = ctx
                    let headlightsOn = frame.policy.vehicleHeadlightsOn
                    drawVehicle(context: &context, car: car, sample: sample, headlightsOn: headlightsOn, hazardOn: hazard)
                    guard renderStyle == .sprites else { return }
                    if headlightsOn, let cone = CityRenderPolicies.headlightCone(band: band) {
                        drawHeadlightCone(context: &context, at: anchor, heading: car.voxelHeading.direction, cone: cone)
                    }
                    // Queued cars idle with hazard blinkers on.
                    CityWeatherFX.drawHazardBlinker(
                        context: &context,
                        at: IsoProjection.project(anchor.0, anchor.1, 0.95),
                        time: reduceMotion ? 0.1 : date.timeIntervalSinceReferenceDate + Double(index) * 0.17
                    )
                }
                if let start = frame.carHonks[car.id],
                   let progress = CityWorldSimulation.eventProgress(since: start, duration: CityWorldSimulation.carHonkDuration, at: date) {
                    enqueueHonk(queue: &queue, id: car.id, x: car.x, y: car.y, alongX: car.alongX, progress: progress)
                }
            }
        }

        if let gate = scape.worksGate {
            enqueueWorksEntrance(queue: &queue, gate: gate, pending: frame.cpuPending, identity: frame.identity, camera: camera, band: band,
                                 date: date, sample: sample, lighting: lighting, visibleRect: plan.visibleRect)
        }

        let ferry = frame.vehicles.ferry
        if voxelFrame != nil {
            enqueueVoxelWaterfront(queue: &queue, visibleRect: plan.visibleRect, lighting: lighting,
                                   ferryDocked: ferry.isDocked)
        }
        let ferryBounds = ferryVisualBounds(for: ferry)
        if voxelFrame != nil, plan.visibleRect.intersects(ferryBounds.insetBy(dx: -24, dy: -22)) {
            enqueueVoxelFerry(queue: &queue, ferry: ferry, bounds: ferryBounds, load: CGFloat(vitals.allocationFraction),
                              horn: frame.ferryHorn, date: date, sample: sample, lighting: lighting)
        } else if plan.visibleRect.intersects(ferryBounds.insetBy(dx: -24, dy: -22)),
           case let .ferry(ahead, behind, _) = ferry.kind {
            let size = CityScale.Watercraft.ferry
            let pos = ferry.worldPosition
            let theta = CitySpriteAtlas.headingRadians(dx: ahead.x - pos.x, dy: ahead.y - pos.y)
            let ferryPoint = IsoProjection.project(pos.x, pos.y, 0.05)
            let aheadPoint = IsoProjection.project(ahead.x, ahead.y, 0.04)
            let behindPoint = IsoProjection.project(behind.x, behind.y, 0.04)
            let wakeCount = 3 + Int(round(vitals.allocationFraction * 4))
            let loadFraction = CGFloat(vitals.allocationFraction)
            queue.enqueue(
                CitySceneEntity(
                    id: ferry.id,
                    layer: .world,
                    anchor: CityWorldAnchor(x: pos.x, y: pos.y, z: 0.05),
                    sortKey: IsoProjection.sortKey(x: pos.x, y: pos.y),
                    box: .around(x: pos.x, y: pos.y, radius: size.length / 2, z0: 0, z1: size.height),
                    screenBounds: ferryBounds,
                    projectedVisualBounds: ferryBounds,
                    hitTarget: staticPaths.bridgeTop.contains(ferryPoint) ? nil : .ferry
                )
            ) { [self] ctx in
                var context = ctx
                // The ferry passes under the bridge: the deck stays on top.
                context.clip(to: staticPaths.bridgeTop, options: .inverse)
                let rawTrailX = behindPoint.x - aheadPoint.x
                let rawTrailY = behindPoint.y - aheadPoint.y
                let trailLen = hypot(rawTrailX, rawTrailY)
                if !ferry.isDocked, trailLen > 0.001 {
                    let tx = rawTrailX / trailLen
                    let ty = rawTrailY / trailLen
                    let px = -ty
                    let py = tx
                    let foamColor = nightified(
                        Self.mixed(CalmCityStyle.water, CalmCityStyle.paper, 0.82),
                        sample: sample,
                        attenuation: 0.78
                    )
                    for step in 0..<wakeCount {
                        let tStep = CGFloat(step)
                        let dist = 8.0 + tStep * (2.6 + 0.9 * loadFraction)
                        let spread = 2.0 + tStep * (0.9 + 0.7 * loadFraction)
                        let fade = 1.0 - Double(step) / Double(max(1, wakeCount)) * 0.72
                        let dashW = (2.4 + 1.0 * loadFraction) * CGFloat(0.65 + 0.35 * fade)
                        let dashH: CGFloat = 1.15
                        let color = foamColor.opacity(0.78 * fade)
                        for side: CGFloat in [-1, 1] {
                            let cx = (ferryPoint.x + tx * dist + px * spread * side).rounded()
                            let cy = (ferryPoint.y + ty * dist + py * spread * side).rounded()
                            context.fill(
                                Path(CGRect(x: cx - dashW * 0.5, y: cy - dashH * 0.5, width: dashW, height: dashH)),
                                with: .color(color)
                            )
                        }
                        if step < 2 {
                            let cx = (ferryPoint.x + tx * (dist - 1.2)).rounded()
                            let cy = (ferryPoint.y + ty * (dist - 1.2)).rounded()
                            context.fill(
                                Path(CGRect(x: cx - 1.1, y: cy - 0.55, width: 2.2, height: 1.1)),
                                with: .color(foamColor.opacity(0.60 * fade))
                            )
                        }
                    }
                }
                if !spriteAtlas.drawAnySprite(
                    key: "vehicle.ferry", context: &context, at: ferryPoint, headingRadians: theta,
                    time: date.timeIntervalSinceReferenceDate, reduceMotion: reduceMotion, sample: sample,
                    litFraction: sample.night > 0.25 ? 1.0 : 0
                ) {
                    drawFerryHull(context: &context, at: ferryPoint,
                                  axis: CGVector(dx: -rawTrailX, dy: -rawTrailY), sample: sample)
                }
                drawFerryFX(context: &context, lantern: IsoProjection.project(pos.x, pos.y, CityVoxelVehicles.ferryLanternZ),
                            horn: frame.ferryHorn, date: date, sample: sample)
            }
        }

        // Rows 14-16: Creature Events (Kaiju, UFO Beam, UFO Hull)
        let creatureHistory = CityCreaturePresentation.forLayout(staticPaths.agentLayoutID)
        let kaijuRoaring = kaiju.state == .roarSalute
        let creatureTime = date.timeIntervalSinceReferenceDate
        creatureHistory.updateKaiju(pose: kaiju, now: creatureTime, still: reduceMotion)
        drawKaijuStride(context: &context, history: creatureHistory, now: creatureTime, visible: plan.visibleRect)
        enqueueKaijuFlock(queue: &queue, pose: kaiju, history: creatureHistory, now: creatureTime, visible: plan.visibleRect)
        let kaijuDrawBounds = voxelFrame != nil
            ? CityVoxelKaiju.bounds(at: IsoProjection.project(kaiju.x, kaiju.y))
            : spriteAtlas.projectedSpriteBounds(
                key: "landmark.kaiju", at: IsoProjection.project(kaiju.x, kaiju.y, kaiju.bob), flipX: kaiju.heading < 0
            )
        let kaijuBounds = kaijuDrawBounds ?? CityCreatureGeometry.kaijuProjectedBounds(for: kaiju)
        // The beam can enter the viewport before the creature; it is not a hit target.
        let kaijuCull = kaijuBounds.insetBy(dx: kaiju.skyBeam > 0 ? -230 : kaijuRoaring ? -100 : 0,
                                            dy: kaiju.skyBeam > 0 ? -390 : kaijuRoaring ? -110 : 0)
        if plan.visibleRect.intersects(kaijuCull) {
            if voxelFrame != nil {
                caster.drawVoxelKaiju(context: &context, pose: kaiju)
            } else {
                Self.roundShadow(in: &context, at: IsoProjection.project(kaiju.x, kaiju.y), radius: 2.8,
                                 height: 7, lighting: lighting)
            }
            queue.enqueue(
                CitySceneEntity(
                    id: "kaiju",
                    layer: .world,
                    anchor: CityWorldAnchor(x: kaiju.x, y: kaiju.y, z: 0),
                    sortKey: IsoProjection.sortKey(x: kaiju.x, y: kaiju.y),
                    box: .around(x: kaiju.x, y: kaiju.y, radius: 3.0, z0: 0, z1: 10),
                    screenBounds: kaijuBounds,
                    projectedVisualBounds: kaijuBounds,
                    hitTarget: .kaiju
                )
            ) { [self] ctx in
                var context = ctx
                if voxelFrame != nil {
                    drawVoxelKaiju(context: &context, pose: kaiju)
                    return
                }
                drawKaiju(
                    context: &context,
                    pose: kaiju,
                    sample: sample,
                    detail: CityCreatureDetail(band: band),
                    isRoaring: kaijuRoaring,
                    date: date
                )
                drawKaijuMoodFX(
                    context: &context,
                    pose: kaiju,
                    time: fxTime
                )
            }
        }
        
        let ufoShadowRadius = voxelFrame == nil ? 16 : CityVoxelAerial.world(CityVoxelAerial.ufoRadius) * IsoProjection.s * 1.15
        drawAerialShadow(context: &context, x: ufo.x, y: ufo.y, z: ufo.altitude, radius: ufoShadowRadius,
                         lighting: lighting, visibleRect: plan.visibleRect)
        let voxelUFOBounds = voxelFrame.map { _ in
            CityWorldBox.around(x: ufo.x, y: ufo.y, radius: CityVoxelAerial.world(CityVoxelAerial.ufoRadius),
                                z0: ufo.altitude + CityVoxelAerial.world(CityVoxelAerial.ufoKeel),
                                z1: ufo.altitude + CityVoxelAerial.world(CityVoxelAerial.ufoCrown)).projectedBounds
        }
        if plan.visibleRect.intersects(voxelUFOBounds ?? CityCreatureGeometry.ufoProjectedBounds(for: ufo)) {
            let detail = CityCreatureDetail(band: band)
            
            // Row 15: UFO Beam - compute actual frustum bounds and exclusion
            let center = CGPoint(x: ufo.x, y: ufo.y)
            let groundSize = (detail == .silhouette ? 10.5 : 6.2) * (0.75 + 0.5 * ufo.beam)
            let topSize: CGFloat = 2.2
            let topRect = CityActorFootprints.orientedRectangle(
                center: center,
                heading: CGVector(dx: 1, dy: 0),
                length: topSize,
                width: topSize
            )
            let bottomRect = CityActorFootprints.orientedRectangle(
                center: center,
                heading: CGVector(dx: 1, dy: 0),
                length: groundSize,
                width: groundSize
            )
            let beamProjectedPoints = bottomRect.map { IsoProjection.project($0.x, $0.y, 0.04) } + topRect.map { IsoProjection.project($0.x, $0.y, ufo.altitude - 0.8) }
            let beamBounds = projectedBounds(for: beamProjectedPoints)
            queue.enqueue(
                CitySceneEntity(
                    id: "ufo-beam",
                    layer: .world,
                    anchor: CityWorldAnchor(x: ufo.x, y: ufo.y, z: 0),
                    sortKey: IsoProjection.sortKey(x: ufo.x, y: ufo.y),
                    box: .around(x: ufo.x, y: ufo.y, radius: 1.1, z0: 0, z1: max(1, ufo.altitude - 0.8)),
                    screenBounds: beamBounds
                )
            ) { [self] ctx in
                var context = ctx
                drawUFOBeam(context: &context, event: ufo, sample: sample, detail: detail)
            }
            
            // Only the hull is interactive, not the beam or ground shadow.
            let ufoHullBounds = hitSink.map { _ in
                voxelUFOBounds
                    ?? spriteAtlas.projectedSpriteBounds(key: "landmark.ufo", at: IsoProjection.project(ufo.x, ufo.y, ufo.altitude))
                    ?? CityWorldBox.around(x: ufo.x, y: ufo.y, radius: CityCreatureGeometry.UFO.diameter * 0.43,
                                           z0: ufo.altitude - 1.55, z1: ufo.altitude + CityCreatureGeometry.UFO.domeHeight)
                    .projectedBounds
            }
            queue.enqueue(
                CitySceneEntity(
                    id: "ufo-hull",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: ufo.x, y: ufo.y, z: ufo.altitude),
                    sortKey: IsoProjection.sortKey(x: ufo.x, y: ufo.y),
                    projectedVisualBounds: ufoHullBounds,
                    hitTarget: .ufo,
                    minimumHitRadius: 6
                )
            ) { [self] ctx in
                var context = ctx
                drawUFOHull(context: &context, event: ufo, date: date, sample: sample, detail: detail)
            }
        }
        
        // Row 22: Golem. Every posed mass is a static depth item (see
        // `enqueueStaticWorld`); the neck and head assembly draw here as
        // one item so the neck never paints over the face.
        let winkProgress = frame.titanWinkUntil.flatMap {
            CityWorldSimulation.eventProgress(since: $0.addingTimeInterval(-3.5), duration: 3.5, at: date)
        }
        let titanWinking = winkProgress != nil
        let effectiveTitanWake = titanWinking ? 1 : wake
        let gazeTarget = CityTitanGaze.target(hover: hoverPoint.map(camera.invert), busyCPU: frame.titanWatchPoint,
                                              ufo: ufo, kaiju: kaiju, seconds: fxTime)
        let titanKey = voxelFrame == nil ? spriteAtlas.firstAvailableKey([
            effectiveTitanWake >= 0.5 ? "landmark.titan.awake" : "landmark.titan.sleeping",
            "landmark.titan",
        ]) : nil
        let golemOffset = voxelFrame != nil || titanKey != nil ? titanSpriteWorldOffset(for: golemPose) : .zero
        let titanBounds = golemPose.renderBounds.offsetBy(
            dx: (golemOffset.width - golemOffset.height) * IsoProjection.s,
            dy: (golemOffset.width + golemOffset.height) * IsoProjection.fy
        )
        // Include the offscreen guardian whenever the shadow of its raised
        // canopy (up to 24 world units high) can reach the viewport.
        let reach = 2.4 * CityLighting.maximumShadowLength * sqrt(2) * IsoProjection.s
        let titanVisible = plan.visibleRect.intersects(titanBounds.insetBy(dx: -reach, dy: -reach))
        var leafCanopy: CGPoint?
        if titanVisible && (voxelFrame != nil || titanKey != nil) {
            let offsetX = golemOffset.width
            let offsetY = golemOffset.height
            let anchor = IsoProjection.project(
                golemPose.worldFootprintBounds.midX + offsetX,
                golemPose.worldFootprintBounds.midY + offsetY,
                0
            )
            let atlasTitanBounds = titanKey.flatMap { spriteAtlas.projectedSpriteBounds(key: $0, at: anchor) }
            if voxelFrame != nil {
                let terrace = frame.fantasy.golem.center
                drawGolemTerrace(context: &context, caster: caster, at: IsoProjection.project(terrace.x, terrace.y),
                                 visible: plan.visibleRect)
                caster.drawVoxelTitan(context: &context, at: anchor, wake: effectiveTitanWake, load: frame.titanLoad,
                                      winking: titanWinking, gazeTarget: gazeTarget, date: date)
            } else {
                Self.boxShadow(in: &context, footprint: golemPose.worldFootprintBounds.offsetBy(dx: offsetX, dy: offsetY),
                               height: 5, lighting: lighting)
            }
            if titanWinking {
                if voxelFrame != nil {
                    leafCanopy = CityVoxelTitan.shoulderCanopy(at: anchor, wake: effectiveTitanWake, winking: true)
                } else if let rect = atlasTitanBounds, titanKey == "landmark.titan.awake" {
                    leafCanopy = CGPoint(x: rect.minX + rect.width * 0.78, y: rect.minY + rect.height * 0.24)
                }
            }
            queue.enqueue(
                CitySceneEntity(
                    id: "titan-sprite",
                    layer: .world,
                    anchor: CityWorldAnchor(
                        x: golemPose.worldFootprintBounds.maxX + offsetX,
                        y: golemPose.worldFootprintBounds.maxY + offsetY,
                        z: 0
                    ),
                    sortKey: golemPose.nearSortKey + offsetX + offsetY,
                    box: {
                        let footprint = golemPose.worldFootprintBounds.offsetBy(dx: offsetX, dy: offsetY)
                        return CityWorldBox(x: footprint.minX, y: footprint.minY, w: footprint.width, d: footprint.height, z0: 0, z1: 5)
                    }(),
                    screenBounds: titanBounds,
                    projectedVisualBounds: voxelFrame != nil
                        ? CityVoxelTitan.bounds(at: anchor, wake: effectiveTitanWake, winking: titanWinking)
                        : atlasTitanBounds,
                    hitTarget: .titan
                )
            ) { [self] ctx in
                var context = ctx
                if voxelFrame != nil {
                    drawVoxelTitan(context: &context, at: anchor, wake: effectiveTitanWake, load: frame.titanLoad,
                                   winking: titanWinking, gazeTarget: gazeTarget, date: date)
                } else if let titanKey {
                    _ = spriteAtlas.drawAnySprite(
                        key: titanKey,
                        context: &context,
                        at: anchor,
                        time: date.timeIntervalSinceReferenceDate,
                        reduceMotion: reduceMotion,
                        sample: sample,
                        litFraction: (0.25 + 0.75 * frame.titanLoad) * CityTitanGaze.eyelidOpenness(wake: effectiveTitanWake)
                    )
                    if let rect = atlasTitanBounds, titanKey == "landmark.titan.awake" || titanKey == "landmark.titan.sleeping" {
                        drawTitanSpriteEye(context: &context, in: rect, awake: titanKey == "landmark.titan.awake",
                                           wake: effectiveTitanWake, load: frame.titanLoad, gazeTarget: gazeTarget)
                    }
                }
                if titanWinking {
                    let headPt = CGPoint(x: anchor.x - 16, y: anchor.y - 36)
                    drawEmoteBubble(
                        key: "emote.spark",
                        context: &context,
                        at: headPt,
                        aboveWorldHeight: 2.0,
                        date: date,
                        sample: sample,
                        scaleMultiplier: 1.5
                    )
                }
            }
        } else if titanVisible {
            Self.boxShadow(in: &context, footprint: golemPose.worldFootprintBounds, height: 5, lighting: lighting)
            let titanHeadBounds = golemPose.head.facets.flatMap(\.projectedPoints).reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            let titanNearSortKey = golemPose.head.worldBounds.maxX + golemPose.head.worldBounds.maxY
            queue.enqueue(
                CitySceneEntity(
                    id: "titan-head",
                    layer: .world,
                    anchor: CityWorldAnchor(
                        x: golemPose.head.worldBounds.maxX,
                        y: golemPose.head.worldBounds.maxY,
                        z: 0
                    ),
                    sortKey: titanNearSortKey,
                    box: CityWorldBox(
                        x: min(golemPose.neck.worldBounds.minX, golemPose.head.worldBounds.minX),
                        y: min(golemPose.neck.worldBounds.minY, golemPose.head.worldBounds.minY),
                        w: max(golemPose.neck.worldBounds.maxX, golemPose.head.worldBounds.maxX)
                            - min(golemPose.neck.worldBounds.minX, golemPose.head.worldBounds.minX),
                        d: max(golemPose.neck.worldBounds.maxY, golemPose.head.worldBounds.maxY)
                            - min(golemPose.neck.worldBounds.minY, golemPose.head.worldBounds.minY),
                        z0: min(golemPose.neck.baseZ, golemPose.head.baseZ),
                        z1: max(golemPose.neck.baseZ + golemPose.neck.height, golemPose.head.baseZ + golemPose.head.height + golemPose.head.domePeak)
                    ),
                    screenBounds: titanHeadBounds,
                    hitTarget: .titan
                )
            ) { [self] ctx in
                var context = ctx
                drawTitanHead(
                    context: &context,
                    sample: sample,
                    date: date,
                    geometry: golemPose,
                    wake: effectiveTitanWake,
                    band: band,
                    gazeTarget: gazeTarget
                )
            }
        }
        
        if titanVisible {
            enqueueGolemMoodFX(
                queue: &queue,
                golemPose: golemPose,
                spriteOffset: golemOffset,
                load: frame.titanLoad,
                winkProgress: winkProgress,
                leafCanopy: leafCanopy,
                sample: sample
            )
        }

        // Balloon ground shadow is painted before the depth queue.
        if frame.policy.balloonsFlying {
            let balloon = frame.balloon
            let geometry = Self.balloonGeometry(model: balloon, bounds: bounds)
            drawAerialShadow(context: &context, x: geometry.x, y: geometry.y, z: geometry.z,
                             radius: 2.2 * IsoProjection.s, lighting: lighting, visibleRect: plan.visibleRect)
            let balloonVisualBounds = hitSink.map { _ in
                if voxelFrame != nil { return geometry.projectedBounds }
                return spriteAtlas.projectedSpriteBounds(
                    key: "landmark.balloon",
                    at: IsoProjection.project(geometry.x, geometry.y, geometry.z - geometry.radius * 1.45)
                ) ?? geometry.projectedBounds
            }
            queue.enqueue(
                CitySceneEntity(
                    id: "balloon",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: geometry.x, y: geometry.y, z: geometry.z),
                    sortKey: IsoProjection.sortKey(x: geometry.x, y: geometry.y),
                    projectedVisualBounds: balloonVisualBounds,
                    hitTarget: .balloon,
                    minimumHitRadius: 6
                )
            ) { [self] ctx in
                var context = ctx
                drawHotAirBalloon(context: &context, visibleRect: plan.visibleRect, date: date, sample: sample,
                                  lighting: lighting, band: band, liveModel: balloon, liveGeometry: geometry)
            }
        }
        drawDirectorGroundEvents(context: &context, frame: frame, date: date, sample: sample)
        enqueueDirectorEvents(queue: &queue, frame: frame, date: date, sample: sample, band: band)
        enqueueFantasy(queue: &queue, context: &context, caster: caster, frame: frame, plan: plan,
                       date: date, sample: sample, golemPose: golemPose, golemOffset: golemOffset,
                       titanWake: effectiveTitanWake, titanWinking: titanWinking,
                       titanVisible: titanVisible, creatureHistory: creatureHistory)

        // Row 21: Birds
        let ink = nightified(CalmCityStyle.ink, sample: sample).opacity(0.90)
        // Moonlit gulls go slate instead of glowing paper-white.
        let plumage = nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.85)
        for (birdIndex, bird) in CityWhimsy.birds(
            date: date, reduceMotion: reduceMotion, active: frame.policy.birdsActive, scatterSince: frame.birdScatterAt
        ).enumerated() {
            let wx = bounds.minX + (bird.x + 20) / 200 * bounds.width
            let wy = bounds.minY + (bird.y - 6) / 48 * bounds.height
            let point = IsoProjection.project(wx, wy, bird.z)
            guard plan.visibleRect.insetBy(dx: -2, dy: -2).contains(point) else { continue }
            queue.enqueue(
                CitySceneEntity(
                    id: "bird-\(birdIndex)",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: wx, y: wy, z: bird.z),
                    sortKey: IsoProjection.sortKey(x: wx, y: wy),
                    screenBounds: nil
                )
            ) { ctx in
                var context = ctx
                let point = IsoProjection.project(wx, wy, bird.z)
                let wing = CGFloat(0.42 + 0.22 * sin(bird.flapPhase))
                drawOutlinedVoxelBox(
                    context: &context,
                    at: point,
                    w: 0.9,
                    d: 0.46 + wing * 0.4,
                    h: 0.18,
                    z0: 0,
                    top: plumage.opacity(0.78),
                    se: plumage.opacity(0.58),
                    sw: plumage.opacity(0.44),
                    ink: ink
                )
            }
        }
        
        // Draw the unified queue
        queue.draw(context: &context, hitSink: hitSink)
        let skyStart = CityFrameProfiler.start()
        drawMoodSky(
            worldContext: &context,
            screenContext: &overlayContext,
            size: size,
            mood: mood,
            plan: plan,
            sample: sample,
            time: fxTime,
            policy: frame.policy,
            flash: flash,
            lightningTargets: flash > 0.02
                ? lightningTargets(mood: mood, plan: plan, camera: camera, size: size, kaiju: kaiju,
                                   titan: titanBounds, time: fxTime)
                : (nil, nil)
        )
        CityFrameProfiler.stop(.skyFX, skyStart)
        let labelsStart = CityFrameProfiler.start()
        defer { CityFrameProfiler.stop(.labels, labelsStart) }

        // Reserve the silhouettes before laying out telemetry slips.
        let baseTitan = sleepingTitanGeometry()
        let titanOffset = hasTitanSprite ? titanSpriteWorldOffset(for: baseTitan) : .zero
        let titanRenderBounds = baseTitan.renderBounds.offsetBy(
            dx: (titanOffset.width - titanOffset.height) * IsoProjection.s,
            dy: (titanOffset.width + titanOffset.height) * IsoProjection.fy
        )
        let titanScreenOrigin = camera.apply(titanRenderBounds.origin)
        let titanLabelExclusion = CGRect(
            x: titanScreenOrigin.x,
            y: titanScreenOrigin.y,
            width: titanRenderBounds.width * camera.scale,
            height: titanRenderBounds.height * camera.scale
        ).insetBy(dx: -8, dy: -8)
        let routeStops = route.map { routeStops(for: $0, camera: camera) } ?? []
        let pennants = routePennants(context: overlayContext, stops: routeStops)
        drawRouteStakes(context: &overlayContext, stops: routeStops)
        var exclusions = pennants.map(\.reach)
        if band == .province || voxelFrame != nil { exclusions.append(titanLabelExclusion) }
        if voxelFrame != nil, let king = frame.fantasy.yellowKing {
            let foot = camera.apply(IsoProjection.project(king.x, king.y, king.z))
            let height = (CityVoxelEldritch.yellowSignLift + CityVoxelEldritch.yellowSignHeight + 0.2)
                * IsoProjection.fz * camera.scale
            let radius = 2.3 * IsoProjection.s * camera.scale
            exclusions.append(CGRect(x: foot.x - radius, y: foot.y - height, width: 2 * radius,
                                     height: height).insetBy(dx: -6, dy: -8))
        }
        if voxelFrame != nil, let dragon = frame.fantasy.dragon {
            let rect = CityDragonScene.bounds(at: IsoProjection.project(dragon.x, dragon.y, dragon.z),
                                              angle: CityVoxelStack.angleStep(heading: dragon.heading))
            exclusions.append(CGRect(origin: camera.apply(rect.origin),
                                     size: CGSize(width: rect.width * camera.scale, height: rect.height * camera.scale)))
        }
        drawLabels(
            context: &context,
            overlayContext: &overlayContext,
            plots: plan.onscreenPlots,
            scale: camera.scale,
            date: date,
            camera: camera,
            band: band,
            palette: palette,
            visibleRect: plan.viewport,
            telemetry: frame.telemetry,
            exclusionRects: exclusions
        )
        drawRoutePennants(context: &overlayContext, pennants: pennants)
        let bubbleOpacity = bubble.map { CityBubbleTiming.opacity(shownAt: $0.shownAt, now: date) } ?? 0
        if let hoverPoint, let entity = hitSink?.entity(at: hoverPoint), let target = entity.hitTarget,
           bubbleOpacity == 0 || bubble?.target != target || bubble?.entityID != entity.id,
           let text = CityWhyText.text(for: target, frame: frame, scape: scape, band: band) {
            drawWhyBubble(context: &overlayContext, text: text, at: hoverPoint, size: size)
        }
        if let selectedPlotID, let selectedPlot = scape.plots.first(where: { $0.id == selectedPlotID }) {
            drawSelectionOutline(context: &context, plot: selectedPlot)
        }
        if let bubble, bubbleOpacity > 0,
           let bounds = hitSink?.visualBounds(for: bubble.target, entityID: bubble.entityID),
           bounds.intersects(CGRect(origin: .zero, size: size)),
           let text = CityWhyText.text(for: bubble.target, frame: frame, scape: scape, band: band) {
            drawWhyBubble(context: &overlayContext, text: text, at: CGPoint(x: bounds.midX, y: bounds.minY),
                          size: size, opacity: bubbleOpacity, pointer: true)
        }
        drawFreshnessOverlay(context: &overlayContext, size: size, state: refreshState, date: date)
    }

    // MARK: - Shared drawing primitives

    func nightColor(_ r: Double, _ g: Double, _ b: Double, sample: CityPalette.Sample, attenuation: Double = 1) -> Color {
        CityPalette.nightify(RGB(r: r, g: g, b: b), night: sample.night * attenuation).color
    }

    /// Keyline: a fine, slightly open ink line so faces read as printed
    /// planes with a drawn edge rather than as sticker outlines.
    /// Daylight outline ink; clay exports and other sky-less captures use it as is.
    static let dayOutlineInk = CalmCityStyle.ink.color.opacity(0.66)

    /// Outline ink that darkens with the hour, so edges never glow as a
    /// lighter plum halo against moonlit surfaces.
    func outlineInk(_ sample: CityPalette.Sample) -> Color {
        nightified(CalmCityStyle.ink, sample: sample).opacity(0.66)
    }

    /// Mixes two token colors in the 0...255 domain.
    nonisolated static func mixed(_ lower: RGB, _ upper: RGB, _ amount: Double) -> RGB {
        RGB(
            r: lower.r + (upper.r - lower.r) * amount,
            g: lower.g + (upper.g - lower.g) * amount,
            b: lower.b + (upper.b - lower.b) * amount
        )
    }

    /// A world-surface token darkened toward the plum night for the sample.
    func nightified(_ token: RGB, sample: CityPalette.Sample, attenuation: Double = 1) -> Color {
        CityPalette.nightify(token, night: sample.night * attenuation).color
    }

    func projectedBounds(for points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
    }




    func fillSoftRadialEllipse(
        context: inout GraphicsContext,
        center: CGPoint,
        radiusX: CGFloat,
        radiusY: CGFloat,
        color: Color
    ) {
        guard radiusX > 0, radiusY > 0 else { return }
        var ellipseContext = context
        ellipseContext.concatenate(
            CGAffineTransform(translationX: center.x, y: center.y)
                .scaledBy(x: 1, y: radiusY / radiusX)
                .translatedBy(x: -center.x, y: -center.y)
        )
        ellipseContext.fill(
            Path(
                ellipseIn: CGRect(
                    x: center.x - radiusX,
                    y: center.y - radiusX,
                    width: radiusX * 2,
                    height: radiusX * 2
                )
            ),
            with: .radialGradient(
                Gradient(colors: [color, .clear]),
                center: center,
                startRadius: 0,
                endRadius: radiusX
            )
        )
    }

    func outlinedVoxelBox(
        context: inout GraphicsContext,
        x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, h: CGFloat, z0: CGFloat = 0,
        top: Color, se: Color, sw: Color, outlineWidth: CGFloat, ink: Color
    ) {
        let a = IsoProjection.project(x, y, h), b = IsoProjection.project(x + w, y, h)
        let c = IsoProjection.project(x + w, y + d, h), e = IsoProjection.project(x, y + d, h)
        let b0 = IsoProjection.project(x + w, y, z0), c0 = IsoProjection.project(x + w, y + d, z0)
        let e0 = IsoProjection.project(x, y + d, z0)
        let topFace = [a, b, c, e], rightFace = [b, b0, c0, c], leftFace = [e, c, c0, e0]
        fill(context: &context, topFace, color: top)
        fill(context: &context, rightFace, color: se)
        fill(context: &context, leftFace, color: sw)
        stroke(context: &context, [a, b, c, e, a], color: ink, width: outlineWidth)
        stroke(context: &context, [b, b0, c0, e0, e], color: ink, width: outlineWidth)
        stroke(context: &context, [c, c0], color: ink, width: outlineWidth)
    }

    func outlinedFacet(context: inout GraphicsContext, _ points: [CGPoint], color: Color, ink: Color) {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        context.fill(path, with: .color(color))
        context.stroke(path, with: .color(ink), lineWidth: 0.8)
    }

    func drawExtrudedFootprint(
        context: inout GraphicsContext,
        vertices: [CGPoint],
        lowerZ: CGFloat,
        upperZ: CGFloat,
        top: Color,
        right: Color,
        left: Color,
        rimWidth: CGFloat = 0
    ) {
        let solid = CityExtrudedFootprint(
            vertices: vertices,
            lowerZ: lowerZ,
            upperZ: upperZ
        )
        fill(context: &context, solid.projectedTop, color: top)
        for side in solid.visibleSides {
            fill(
                context: &context,
                side.points,
                color: side.shade == .right ? right : left
            )
        }
        if rimWidth > 0, let first = solid.projectedTop.first {
            stroke(
                context: &context,
                solid.projectedTop + [first],
                color: .white.opacity(0.16),
                width: rimWidth
            )
        }
    }

    private func enqueueExitPuff(plot: CityPlot, progress: Double, hazard: Bool,
                                 reduceMotion: Bool, queue: inout CityLiveQueue) {
        let x = plot.x + plot.w * 0.82
        let y = plot.y + plot.d * 0.84
        let t = reduceMotion ? 0.32 : progress
        let fade = reduceMotion ? 0.72 : min(1, progress * 12) * (1 - progress)
        let voxel = renderStyle == .voxel
        let base = hazard ? Color(red: 0.98, green: 0.41, blue: 0.30) : Color(red: 0.79, green: 0.88, blue: 0.86)
        let light = hazard ? Color(red: 1.0, green: 0.73, blue: 0.30) : Color(red: 0.96, green: 0.97, blue: 0.88)
        queue.enqueue(CitySceneEntity(
            id: hazard ? "hazard-sigh-\(plot.id)" : "exit-puff-\(plot.id)",
            layer: .aerial, anchor: CityWorldAnchor(x: x, y: y, z: 1.2),
            sortKey: IsoProjection.sortKey(x: x, y: y), screenBounds: nil
        )) { context in
            for i in 0..<(hazard ? 5 : 3) {
                let offset = CGFloat(i) - (hazard ? 2 : 1)
                let drift = CGFloat(0.42 + t * 0.9)
                let rise = CGFloat(0.35 + t * (hazard ? 3.1 : 2.1)) - abs(offset) * 0.16
                let p = IsoProjection.project(x + offset * drift, y - offset * drift * 0.35, rise)
                let r = CGFloat(hazard ? 0.95 : 0.75) + CGFloat(t * 0.7)
                let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
                context.fill(voxel ? Path(rect) : Path(ellipseIn: rect),
                             with: .color((i.isMultiple(of: 2) ? light : base).opacity(fade * 0.9)))
            }
        }
    }

    private func drawOutlinedVoxelBox(
        context: inout GraphicsContext,
        x: CGFloat,
        y: CGFloat,
        w: CGFloat,
        d: CGFloat,
        h: CGFloat,
        z0: CGFloat = 0,
        top: Color,
        se: Color,
        sw: Color,
        ink: Color
    ) {
        let a = IsoProjection.project(x, y, z0 + h)
        let b = IsoProjection.project(x + w, y, z0 + h)
        let c = IsoProjection.project(x + w, y + d, z0 + h)
        let e = IsoProjection.project(x, y + d, z0 + h)
        let b0 = IsoProjection.project(x + w, y, z0)
        let c0 = IsoProjection.project(x + w, y + d, z0)
        let e0 = IsoProjection.project(x, y + d, z0)
        for (face, color) in [
            ([a, b, c, e], top),
            ([b, b0, c0, c], se),
            ([e, c, c0, e0], sw),
        ] {
            fill(context: &context, face, color: color)
            stroke(context: &context, face + [face[0]], color: ink, width: 0.7)
        }
    }

    func drawOutlinedVoxelBox(
        context: inout GraphicsContext,
        at point: CGPoint,
        w: CGFloat,
        d: CGFloat,
        h: CGFloat,
        z0: CGFloat,
        top: Color,
        se: Color,
        sw: Color,
        ink: Color,
        outlineWidth: CGFloat = 0.9
    ) {
        let origin = IsoProjection.project(0, 0)
        let xEnd = IsoProjection.project(w / 2, 0)
        let yEnd = IsoProjection.project(0, d / 2)
        let zEnd = IsoProjection.project(0, 0, z0)
        let hEnd = IsoProjection.project(0, 0, h)
        let xAxis = CGSize(width: xEnd.x - origin.x, height: xEnd.y - origin.y)
        let yAxis = CGSize(width: yEnd.x - origin.x, height: yEnd.y - origin.y)
        let zAxis = CGSize(width: zEnd.x - origin.x, height: zEnd.y - origin.y)
        let hAxis = CGSize(width: hEnd.x - origin.x, height: hEnd.y - origin.y)
        let base = CGPoint(x: point.x - xAxis.width - yAxis.width, y: point.y - xAxis.height - yAxis.height)
        let a = CGPoint(x: base.x + zAxis.width + hAxis.width, y: base.y + zAxis.height + hAxis.height)
        let b = CGPoint(x: a.x + xAxis.width * 2, y: a.y + xAxis.height * 2)
        let c = CGPoint(x: b.x + yAxis.width * 2, y: b.y + yAxis.height * 2)
        let e = CGPoint(x: a.x + yAxis.width * 2, y: a.y + yAxis.height * 2)
        let b0 = CGPoint(x: base.x + zAxis.width + xAxis.width * 2, y: base.y + zAxis.height + xAxis.height * 2)
        let c0 = CGPoint(x: b0.x + yAxis.width * 2, y: b0.y + yAxis.height * 2)
        let e0 = CGPoint(x: base.x + zAxis.width + yAxis.width * 2, y: base.y + zAxis.height + yAxis.height * 2)
        for (face, color) in [
            ([a, b, c, e], top),
            ([b, b0, c0, c], se),
            ([e, c, c0, e0], sw),
        ] {
            fill(context: &context, face, color: color)
        }
        stroke(context: &context, [a, b, c, e, a], color: .white.opacity(0.16), width: outlineWidth)
    }

    func box(context: inout GraphicsContext, x: CGFloat, y: CGFloat, w: CGFloat, d: CGFloat, h: CGFloat, z0: CGFloat = 0, top: Color, se: Color, sw: Color, topStroke: Color? = nil) {
        let a = IsoProjection.project(x, y, h), b = IsoProjection.project(x + w, y, h), c = IsoProjection.project(x + w, y + d, h), e = IsoProjection.project(x, y + d, h)
        let b0 = IsoProjection.project(x + w, y, z0), c0 = IsoProjection.project(x + w, y + d, z0), e0 = IsoProjection.project(x, y + d, z0)
        fill(context: &context, [a, b, c, e], color: top); fill(context: &context, [b, b0, c0, c], color: se); fill(context: &context, [e, c, c0, e0], color: sw)
        if let topStroke { stroke(context: &context, [a, b, c, e, a], color: topStroke, width: 0.6) }
    }


    func fill(context: inout GraphicsContext, _ points: [CGPoint], color: Color) { var path = Path(); path.addLines(points); path.closeSubpath(); context.fill(path, with: .color(color)) }
    func stroke(context: inout GraphicsContext, _ points: [CGPoint], color: Color, width: CGFloat) { var path = Path(); path.addLines(points); context.stroke(path, with: .color(color), lineWidth: width) }

    // MARK: - Stable hashes

    nonisolated static func byteHash(_ value: String) -> Int {
        value.utf8.reduce(2_166_136_261) { ($0 ^ Int($1)) &* 16_777_619 }
    }

func stableByteHash(_ value: String) -> Int {
    Self.stableByteHash(value)
}

private static func stableByteHash(_ value: String) -> Int {
    value.utf8.reduce(2_166_136_261) { ($0 ^ Int($1)) &* 16_777_619 }
}
}

extension CityRenderer {
    /// Plaza fountains and balloon carts, at the slab height their
    /// loiterers stand on.
    func enqueuePlazas(queue: inout CityLiveQueue, plan: CityRenderPlan, band: ZoomBand, vitals: ClusterVitals,
                       sample: CityPalette.Sample, date: Date, opacity actorOpacity: Double) {
        let fountainKey = spriteAtlas.firstAvailableKey(band == .province ? ["prop.fountain"] : ["prop.fountain.anim", "prop.fountain"])
        let cartKey = spriteAtlas.firstAvailableKey(["prop.cart"])
        let lighting = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm)
        let caster = shadowPainter(lighting)
        let visible = plan.visibleRect.insetBy(dx: -24, dy: -24)
        for (plazaIndex, plaza) in scape.plazas.enumerated() {
            // Plazas sit on their block's plot slab; the basin and cart
            // stand at the slab height their loiterers walk on.
            let baseZ = scape.groundZ(x: plaza.x, y: plaza.y)
            let fountainPt = IsoProjection.project(plaza.x, plaza.y, baseZ)
            if visible.contains(fountainPt) {
                let fountain = CityScale.Prop.fountain
                let box = CityWorldBox.around(x: plaza.x, y: plaza.y, radius: CityPlaza.fountainRadius,
                                              z0: baseZ, z1: baseZ + fountain.height)
                let bounds = box.projectedBounds
                let voxel = voxelFrame != nil
                let spriteBounds = voxel ? nil : fountainKey.flatMap { spriteAtlas.projectedSpriteBounds(key: $0, at: fountainPt) }
                queue.shadows.add(on: receiver(x: plaza.x, y: plaza.y, z: baseZ, plan: plan)) { ctx in
                    if voxel {
                        var shadow = ctx
                        shadow.opacity *= actorOpacity
                        caster.drawVoxelFountain(context: &shadow, at: fountainPt, surfaceZ: baseZ, frame: 0, sample: sample)
                    } else {
                        Self.roundShadow(in: &ctx, at: fountainPt, radius: CityPlaza.fountainRadius,
                                         height: fountain.height, lighting: lighting, opacity: actorOpacity)
                    }
                }
                let fountainSpeed = 0.6 + 1.8 * vitals.allocationFraction
                let fountainPhase = Double(plazaIndex) * 0.45
                queue.enqueue(
                    CitySceneEntity(
                        id: "plaza-fountain-\(plazaIndex)",
                        layer: .world,
                        anchor: CityWorldAnchor(x: plaza.x, y: plaza.y, z: baseZ),
                        sortKey: IsoProjection.sortKey(x: plaza.x, y: plaza.y),
                        box: box,
                        screenBounds: spriteBounds.map { bounds.union($0) } ?? bounds,
                        projectedVisualBounds: spriteBounds
                    )
                ) { [self] ctx in
                    var context = ctx
                    if voxel {
                        context.opacity *= actorOpacity
                        let frame = Self.fountainFrame(date: date, speed: fountainSpeed, phase: fountainPhase,
                                                       reduceMotion: reduceMotion)
                        drawVoxelFountain(context: &context, at: fountainPt, surfaceZ: baseZ, frame: frame, sample: sample)
                        return
                    }
                    if let fountainKey, spriteAtlas.drawAnySprite(
                        key: fountainKey,
                        context: &context,
                        at: fountainPt,
                        time: date.timeIntervalSinceReferenceDate,
                        phaseOffset: fountainPhase,
                        speedMultiplier: fountainSpeed,
                        reduceMotion: reduceMotion,
                        sample: sample,
                        litFraction: sample.night > 0.2 ? 0.6 : 0.0,
                        opacity: actorOpacity
                    ) { return }
                    context.opacity *= actorOpacity
                    drawFountainBasin(context: &context, center: CGPoint(x: plaza.x, y: plaza.y), baseZ: baseZ,
                                      sample: sample, time: date.timeIntervalSinceReferenceDate * fountainSpeed + fountainPhase)
                }
            }
            let cartX = plaza.cart.x
            let cartY = plaza.cart.y
            let cart = CityScale.Prop.cart
            let cartFoot = IsoProjection.project(cartX, cartY, baseZ)
            guard visible.contains(cartFoot) else { continue }
            let voxelCart = voxelFrame != nil
            let cartAngle = Self.cartAngle(plazaIndex: plazaIndex)
            queue.shadows.add(on: receiver(x: cartX, y: cartY, z: baseZ, plan: plan)) { ctx in
                if voxelCart {
                    var shadow = ctx
                    shadow.opacity *= actorOpacity
                    caster.drawVoxelCart(context: &shadow, at: cartFoot, angle: cartAngle, surfaceZ: baseZ,
                                         frame: 0, sample: sample)
                } else {
                    Self.roundShadow(in: &ctx, at: cartFoot, radius: CityPlaza.cartRadius,
                                     height: cart.height, lighting: lighting, opacity: actorOpacity)
                }
            }
            let cartBox = CityWorldBox.around(x: cartX, y: cartY, radius: CityPlaza.cartRadius, z0: baseZ, z1: baseZ + cart.height)
            let bounds = cartBox.projectedBounds
            let spriteBounds = voxelCart ? nil : cartKey.flatMap { spriteAtlas.projectedSpriteBounds(key: $0, at: cartFoot) }
            queue.enqueue(
                CitySceneEntity(
                    id: "plaza-cart-\(plazaIndex)",
                    layer: .world,
                    anchor: CityWorldAnchor(x: cartX, y: cartY, z: baseZ),
                    sortKey: IsoProjection.sortKey(x: cartX, y: cartY),
                    box: cartBox,
                    screenBounds: spriteBounds.map { bounds.union($0) } ?? bounds,
                    projectedVisualBounds: spriteBounds
                )
            ) { [self] ctx in
                var context = ctx
                if voxelCart {
                    context.opacity *= actorOpacity
                    let frame = reduceMotion ? 0 : Int(date.timeIntervalSinceReferenceDate * 2.2 + Double(plazaIndex)) & 3
                    drawVoxelCart(context: &context, at: cartFoot, angle: cartAngle, surfaceZ: baseZ,
                                  frame: frame, sample: sample)
                    return
                }
                if let cartKey,
                   spriteAtlas.drawAnySprite(
                       key: cartKey,
                       context: &context,
                       at: cartFoot,
                       time: date.timeIntervalSinceReferenceDate,
                       reduceMotion: reduceMotion,
                       sample: sample,
                       litFraction: sample.night > 0.2 ? 1.0 : 0.25,
                       opacity: actorOpacity
                   ) {
                    return
                }
                let basketTop = cart.height * 0.25
                let tie = IsoProjection.project(cartX, cartY, baseZ + basketTop)
                let wood = Color(red: 0.38, green: 0.22, blue: 0.12)
                context.opacity *= actorOpacity
                self.box(context: &context, x: cartX - cart.length / 2, y: cartY - cart.width / 2,
                    w: cart.length, d: cart.width, h: baseZ + basketTop, z0: baseZ,
                    top: wood, se: wood.opacity(0.85), sw: wood.opacity(0.7))
                let colors: [Color] = [.orange, .mint, .pink]
                let radius = cart.height * IsoProjection.fz * 0.18
                for (index, offset) in [-1.0, 0, 1.0].enumerated() {
                    let balloon = CGPoint(x: tie.x + offset * cart.width * 0.25 * IsoProjection.s,
                                          y: cartFoot.y - cart.height * IsoProjection.fz + radius * (index == 1 ? 1 : 1.5))
                    context.fill(Path(ellipseIn: CGRect(x: balloon.x - radius * 0.75, y: balloon.y - radius,
                                                        width: radius * 1.5, height: radius * 2)),
                                 with: .color(colors[index].opacity(0.92)))
                    stroke(context: &context, [CGPoint(x: balloon.x, y: balloon.y + radius), tie],
                           color: .white.opacity(0.5), width: 0.45)
                }
            }
        }
    }
}

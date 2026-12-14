import AppKit
import SwiftUI

@MainActor
struct CityRenderer {
    let scape: CityScape
    let staticPaths: CitySceneStaticPaths
    let reduceMotion: Bool
    /// Settled per-plot density stages (0...10); missing plots are baseline.
    var densityStages: [String: Int] = [:]
    let isInteracting: Bool
    var voxelFrame: CityVoxelFrame?
    var sitePoses: [String: SitePose] = [:]
    var shadowLighting: CityLighting.Sample?
    var telemetry: CityTelemetryDirectives?
    var buildingPlans: [BuildingID: BuildingPlan] = [:]
    var occupiedRooms: Set<RoomID> = []
    var storm = false
    var ruinTiers: [String: RuinTier]?
    var ruinAprons: [CGRect] = []
    var ruinTime: TimeInterval = 0
    var power = CityBlockPower()
    var roadCondition: CityRoadCondition?


    init(
        scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        reduceMotion: Bool,
        densityStages: [String: Int] = [:],
        isInteracting: Bool = false
    ) {
        self.scape = scape
        self.staticPaths = staticPaths
        self.reduceMotion = reduceMotion
        self.densityStages = densityStages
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
        hitSink: CitySceneHitSink? = nil,
        tooltipHUD: [CGRect] = []
    ) {
        var renderer = self
        renderer.telemetry = frame.directives.telemetry
        renderer.buildingPlans = frame.buildingPlans
        renderer.occupiedRooms = frame.occupiedRooms
        renderer.sitePoses = frame.sitePoses
        renderer.storm = frame.mood.tier == .storm
        renderer.ruinTiers = frame.directives.ruinTiers
        renderer.ruinAprons = frame.ruinAprons
        renderer.ruinTime = date.timeIntervalSinceReferenceDate
        renderer.power = frame.directives.power
        renderer.roadCondition = frame.roadCondition
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let flash = frame.lightningFlash(time: time, reduceMotion: reduceMotion)
        CityVoxelCache.shared.beginFrame()
        renderer.voxelFrame = CityVoxelFrame(sample: sample, frame: frame, time: time, flash: flash,
                                             cameraScale: camera.scale, interacting: isInteracting,
                                             displayScale: context.environment.displayScale)
        let profile = CityFrameProfiler.start()
        renderer.paintLiveOverlay(
            context: &context, size: size, date: date, sample: sample, palette: palette,
            camera: camera, band: band, frame: frame, refreshState: refreshState,
            hoverPoint: hoverPoint, selectedPlotID: selectedPlotID,
            bubble: bubble, route: route, hitSink: hitSink, flash: flash, tooltipHUD: tooltipHUD
        )
        CityFrameProfiler.stop(.overlay, profile)
    }

    private func paintLiveOverlay(
        context: inout GraphicsContext, size: CGSize, date: Date, sample: CityPalette.Sample,
        palette: AppPalette, camera: CityCamera, band: ZoomBand, frame: CityFrameState,
        refreshState: SnapshotRefreshState, hoverPoint: CGPoint?,
        selectedPlotID: String?, bubble: CityWhyBubble?,
        route: CityRoute?, hitSink: CitySceneHitSink?, flash: Double, tooltipHUD: [CGRect]
    ) {
        guard let voxelFrame else { return }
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
        voxelFrame.viewport = plan.visibleRect.insetBy(dx: -1, dy: -1)
        voxelFrame.worldTransform = context.transform
        let smokePhase = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let lighting = voxelFrame.lighting
        let caster = shadowPainter(lighting)
        let lod = CityDetailLevel(scale: camera.scale, band: band)
        let vitals = frame.vitals
        let kaiju = frame.kaiju
        let ufo = frame.ufo
        let mood = frame.mood
        hitSink?.beginFrame(camera: camera, canyonRim: staticPaths.canyon?.rim)
        drawWaterShimmer(context: &context, date: date, sample: sample, speedMultiplier: frame.riverTempo,
                         mood: mood, policy: frame.policy, visibleRect: plan.visibleRect, hitSink: hitSink,
                         riverAvoidance: frame.riverAvoidance, cthulhu: frame.fantasy.cthulhu,
                         panicSources: frame.directives.panicSources, panicElapsed: frame.directives.panicElapsed)
        let chasm = worksChasmBounds()
        // Layer 1: one depth-sorted pass for every vertical object. The
        // stationary world (buildings, civic islands, trees, lamps, props,
        // parked cars, golem masses) joins the live actors here, so nothing
        // is clipped, skipped or punched: nearer objects paint later.
        var queue = CityLiveQueue()
        let boatCrew = CityWatercraftCrew(agents: frame.agents)
        // One cluster mood drives weather, node FX, wind and walkers.
        let fxTime = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let windSpeed = (0.55 + 2.0 * vitals.allocationFraction) * mood.windSpeedMultiplier
        let bounds = staticPaths.groundWorldBounds
        drawCampgroundClearings(context: &context, plan: plan, chasm: chasm, sample: sample,
                                tentCount: frame.campground.tentCount)
        var pavement = groundReceiver(context, chasm: chasm)
        drawMoodGround(context: &pavement, mood: mood, policy: frame.policy, plan: plan,
                       sample: sample, time: fxTime)
        let wind = TreeWind(date: date, speed: windSpeed, gust: mood.wind)
        func stationary(queue: inout CityLiveQueue, sink: CitySceneHitSink?) {
            let start = CityFrameProfiler.start()
            enqueueStaticWorld(queue: &queue, plan: plan, sample: sample, lighting: lighting, band: band,
                               chasm: chasm, wind: wind, cpuLoadByPlotID: mood.cpuLoadByPlotID, hitSink: sink)
            enqueueVoxelTerrain(queue: &queue, plan: plan)
            CityFrameProfiler.stop(.staticWorld, start)
        }
        func lights(stationary: Bool?) {
            let start = CityFrameProfiler.start()
            gatherLights(into: voxelFrame, plan: plan, band: band, chasm: chasm, frame: frame, date: date,
                         stationary: stationary)
            CityFrameProfiler.stop(.lights, start)
        }
        func staticShadows(_ ink: inout GraphicsContext, shadows: CitySurfaceShadows) {
            var pavement = groundReceiver(ink, chasm: chasm)
            drawPlotStreetShadows(context: pavement, plan: plan, sample: sample, lighting: lighting,
                                  band: band, construction: construction, date: date)
            if let canyon = staticPaths.canyon {
                drawCanyonReceivers(context: &ink, canyon: canyon, plan: plan, lighting: lighting)
            }
            shadows.drawGround(in: &pavement)
        }
        lights(stationary: true)
        var retained: CityProvincePlate?
        let displayScale = context.environment.displayScale
        // Moving lights must cancel stationary and moving directional casts together.
        if band == .province, !isInteracting, construction.isEmpty,
           max(size.width, size.height) * displayScale <= CGFloat(CityBaseLayerPolicy.maxTextureSide) {
            let key = CityProvincePlate.Key(
                layout: staticPaths.agentLayoutID, observation: scape.observationID, camera: camera,
                size: size, scale: displayScale, sample: sample, weather: mood.tier, flash: flash > 0.02,
                still: reduceMotion, interactive: hitSink != nil, stages: densityStages, sites: power.sites,
                telemetry: frame.directives.telemetry, rooms: occupiedRooms, eras: frame.runtimeEras)
            retained = CityProvincePlate.render(key: key, enqueue: stationary, shadows: staticShadows)
            voxelFrame.beginMovingLayer()
        }
        lights(stationary: false)
        if retained == nil { stationary(queue: &queue, sink: hitSink) }
        enqueueVoxelBridge(queue: &queue, visibleRect: plan.visibleRect)
        enqueueShoreline(queue: &queue, visibleRect: plan.visibleRect, lighting: lighting)
        if let pose = frame.rowboat, let rower = boatCrew.rower {
            enqueueVoxelRowboat(queue: &queue, pose: pose, rower: rower,
                                visibleRect: plan.visibleRect, lighting: lighting)
        }
        enqueueNodeMoodFX(queue: &queue, mood: mood, plan: plan, sample: sample, time: fxTime, band: band)
        enqueueTelemetry(queue: &queue, plan: plan, frame: frame, sample: sample, band: band, date: date, hitSink: hitSink)
        enqueueAgents(queue: &queue, frames: frame.agents, plan: plan, sample: sample, date: date, policy: frame.policy,
                      lod: lod, hitSink: hitSink)
        enqueueCampgrounds(queue: &queue, plan: plan, chasm: chasm, frame: frame, sample: sample, band: band, date: date)
        enqueueFestivalLights(queue: &queue, plan: plan, frame: frame, sample: sample, band: band)
        enqueueCommuteCars(queue: &queue, plan: plan, chasm: chasm, frame: frame, sample: sample,
                           band: band, date: date, hitSink: hitSink)
        for car in frame.vehicles.ambient {
            if isCivicRoadPoint((car.x, car.y), chasm: chasm) { continue }
            let descriptor = voxelTrafficDescriptor(car)
            guard plan.visibleRect.insetBy(dx: -16, dy: -16).intersects(descriptor.depthBounds) else { continue }
            queue.shadows.add(on: car.surfaceZ > 0 ? CityBridgeArtwork.receiverID : nil) { ctx in
                caster.drawVehicle(context: &ctx, car: car, sample: sample)
            }
            queue.enqueue(descriptor) { ctx in
                drawVehicle(context: &ctx, car: car, sample: sample, headlightsOn: frame.policy.vehicleHeadlightsOn)
            }
        }

        let actorOpacity = Self.dynamicActorOpacity(lod: lod)
        let leisure = actorOpacity * frame.policy.lawnLeisureOpacity
        var activityParticipants: [String: [CityAgentFrame]] = [:]
        if leisure > 0 {
            for actor in frame.agents where !actor.shelteredIndoors && actor.opacity > 0 {
                if let id = actor.plotID, actor.activity == .kite || actor.activity == .dogWalk || actor.activity == .ballGame {
                    activityParticipants[id, default: []].append(actor)
                }
            }
        }

        for plot in plan.visiblePlots {
            // Row 1: Construction
            if !plot.isCivic, ruinTier(for: plot) == nil, let transition = construction[plot.id] {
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
                                            sample: sample, lighting: lighting, band: band, policy: frame.policy, shadows: shadows)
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
                        policy: frame.policy,
                        speedMultiplier: 0.75 + 0.9 * vitals.allocationFraction
                    )
                }
            }
            
            
            if plot.isCivic {
                let pose = sitePose(for: plot)
                guard pose.powered else { continue }
                enqueueCivicMachinery(
                    queue: &queue,
                    plot: plot,
                    phase: smokePhase,
                    sample: sample,
                    pose: pose
                )
            } 
            
            // Row 5: Lawn props; people are rendered from the core crowd.
            if leisure > 0, !plot.isCivic, plot.mode != .closed, ruinTier(for: plot)?.dark != true,
               !power.stage(for: plot.id).removesBuildings,
               let scene = staticPaths.placement.activities[plot.id],
               !ruinClearsLeisure(at: CGPoint(x: scene.x, y: scene.y)),
               staticPaths.worldLayout.surface(for: scene.footprint, condition: roadCondition) ==
                   (scene.z > 0 ? .activePlaza : .dryMeadowAboveValley) {
                enqueueLeisureActivity(queue: &queue, plotID: plot.id, scene: scene,
                                       participants: activityParticipants[plot.id] ?? [], time: fxTime, sample: sample,
                                       caster: caster, opacity: leisure, windAllocation: mood.wind)
            }
            if !frame.policy.wet, !plot.isCivic, sample.night > 0.3, plot.node.jobs.isEmpty,
               plot.node.totalGPUCount > 0,
               plot.node.freeGPUCount == plot.node.totalGPUCount {
                let anchor = (x: plot.x + plot.w / 2, y: plot.y + plot.d / 2)
                let flies = CityWorldDirector.fireflies(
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
            if !frame.policy.wet, !plot.isCivic, band != .province,
               plot.mode == .lit, GPUTier(rawValue: plot.node.profile) == .h200,
               !power.brownout(plot.id), frame.directives.telemetry[plot.id]?.isStalled != true,
               let tallest = eraHost(for: plot) {
                let angle = CityWorldDirector.searchlightAngle(
                    plotID: plot.id, date: reduceMotion ? Date(timeIntervalSinceReferenceDate: 0) : date
                )
                let focalPoint = frame.directives.focalPoint
                let roof = CityVoxelBuildings.roofAnchor(plot: plot, building: tallest)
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
                        target: focalPoint,
                        visibleRect: plan.visibleRect,
                        cameraScale: camera.scale,
                        sample: sample
                    )
                }
            }

            // Job exit FX share the plot's live overlay.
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
            if !frame.policy.wet, band != .province, let launch = frame.celebrationsByPlot[plot.id],
               (0..<3.2).contains(date.timeIntervalSince(launch)) {
                for (sparkIndex, spark) in CityWorldDirector.fireworkParticles(
                    plotID: plot.id,
                    plotOrigin: CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2),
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
                        let point = IsoProjection.project(spark.x, spark.y, spark.z)
                        CityWeatherFX.drawFirefly(context: &ctx, at: point, tint: spark.tint.color, alpha: 1)
                    }
                }
            }
        }
        
        // Row 11: Bistro furniture and plaza props.
        if actorOpacity > 0 {
            let shops = scape.plots
                .lazy.filter { ($0.mode == .lit || $0.mode == .half) && ruinTier(for: $0)?.dark != true }
                .flatMap(\.shops)
            for (shopIndex, shop) in shops.enumerated() where shop.kind == .cafe {
                // The same seating occupancy registers as `.fixture`.
                let seating = CityPlacementResolver.cafeSeating(for: shop)
                let tableWorld = (x: seating.table.x, y: seating.table.y)
                // Cafés front buildings on the plot slab; seat everyone on it.
                let baseZ = scape.groundZ(x: tableWorld.x, y: tableWorld.y)
                let tableHeight = CityScale.Prop.bistroTable.height
                let tableBox = CityWorldBox.around(x: tableWorld.x, y: tableWorld.y, radius: CityPlacementResolver.cafeTableHalf, z0: baseZ, z1: baseZ + tableHeight)
                let tableProjected = IsoProjection.project(tableWorld.x, tableWorld.y, baseZ + 0.15)
                guard plan.visibleRect.insetBy(dx: -16, dy: -24).contains(tableProjected) else { continue }
                let receiverID = receiver(x: tableWorld.x, y: tableWorld.y, z: baseZ, plan: plan)
                let tableFoot = IsoProjection.project(tableWorld.x, tableWorld.y, baseZ)
                let clearOut = ruinClearsLeisure(at: seating.table)
                let candleLit = !clearOut && sample.night >= CityRenderer.cafeCandleNight
                queue.shadows.add(on: receiverID) { ctx in
                    var shadow = ctx
                    shadow.opacity *= actorOpacity
                    caster.drawVoxel(context: &shadow, key: "prop.bistro.table", at: tableFoot, surfaceZ: baseZ) {
                        CityVoxelProps.bistroTable()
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
                    drawVoxel(context: &context, key: candleLit ? "prop.bistro.table.lit" : "prop.bistro.table",
                              at: tableFoot, surfaceZ: baseZ) {
                        CityVoxelProps.bistroTable(candle: candleLit ? 230 : 0)
                    }
                    return
                }
                let size = CityScale.Prop.bistroChair
                for (seat, point) in seating.patrons.enumerated() {
                    let foot = IsoProjection.project(point.x, point.y, baseZ)
                    let facing = CGVector(dx: tableWorld.x - point.x, dy: tableWorld.y - point.y)
                    let heading = CityVehicleHeading(direction: facing)
                    let angle = heading.angle
                    let dx = heading.direction.dx, dy = heading.direction.dy
                    queue.shadows.add(on: receiverID) { ctx in
                        var shadow = ctx
                        shadow.opacity *= actorOpacity
                        caster.drawVoxel(context: &shadow, key: "prop.bistro.chair.seat", at: foot, angle: angle,
                                         surfaceZ: baseZ, build: CityVoxelProps.bistroChairSeat)
                        caster.drawVoxel(context: &shadow, key: "prop.bistro.chair.back", at: foot, angle: angle,
                                         surfaceZ: baseZ, build: CityVoxelProps.bistroChairBack)
                    }
                    let seatBox = CityWorldBox.around(x: point.x, y: point.y, radius: size.width / 2,
                                                     z0: baseZ, z1: baseZ + CityScale.world(CityScale.bistroChairSeatHeightTexels))
                    queue.enqueue(.init(id: "cafe-seat-\(shopIndex)-\(seat)", anchor: .init(x: point.x, y: point.y, z: baseZ),
                                        sortKey: seatBox.centroidKey - 0.001, box: seatBox)) { ctx in
                        var canvas = ctx
                        canvas.opacity *= actorOpacity
                        drawVoxel(context: &canvas, key: "prop.bistro.chair.seat", at: foot, angle: angle,
                                  surfaceZ: baseZ, build: CityVoxelProps.bistroChairSeat)
                    }
                    let backOffset = (size.length - CityScale.world(1)) / 2
                    let x = point.x - backOffset * dx, y = point.y - backOffset * dy
                    let w = abs(dy) * size.width + abs(dx) * CityScale.world(1)
                    let d = abs(dx) * size.width + abs(dy) * CityScale.world(1)
                    let backBox = CityWorldBox(x: x - w / 2, y: y - d / 2, w: w, d: d, z0: baseZ, z1: baseZ + size.height)
                    queue.enqueue(.init(id: "cafe-back-\(shopIndex)-\(seat)", anchor: .init(x: x, y: y, z: baseZ),
                                        sortKey: backBox.centroidKey, box: backBox)) { ctx in
                        var canvas = ctx
                        canvas.opacity *= actorOpacity
                        drawVoxel(context: &canvas, key: "prop.bistro.chair.back", at: foot, angle: angle,
                                  surfaceZ: baseZ, build: CityVoxelProps.bistroChairBack)
                    }
                }
            }

            enqueuePlazas(queue: &queue, plan: plan, band: band, vitals: vitals, sample: sample, date: date,
                          opacity: actorOpacity, celebration: frame.directives.celebrationPulse)
        }
        
        // Row 12: Commuters - per-car extraction + waiting queue crowd
        // Province waiters and the GPU-queue line are agents now; queued
        // cars still idle along the commuter lane at city and street zoom.
        if band != .province {
            let queueCull = plan.visibleRect.insetBy(dx: -32, dy: -32)
            for (index, car) in frame.vehicles.queue.enumerated() {
                guard case .queued = car.kind, queueCull.contains(IsoProjection.project(car.x, car.y, car.surfaceZ)) else { continue }
                let anchor = (car.x, car.y)
                let hazard = CityVoxelVehicles.hazardIsOn(at: date, reduceMotion: reduceMotion, index: index)
                queue.shadows.add(on: car.surfaceZ > 0 ? CityBridgeArtwork.receiverID : nil) { ctx in
                    caster.drawVehicle(context: &ctx, car: car, sample: sample, hazardOn: hazard)
                }
                queue.enqueue(
                    CitySceneEntity(
                        id: car.id,
                        layer: .world,
                        anchor: CityWorldAnchor(x: anchor.0, y: anchor.1, z: car.surfaceZ + 0.5),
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
                    if let key = telemetryQueueEmote(jobID: car.pendingJobID) {
                        drawEmoteBubble(key: key, context: &context, at: IsoProjection.project(car.x, car.y, car.surfaceZ),
                                        aboveWorldHeight: car.roadStyle.height, date: date, sample: sample)
                    }
                    return
                }
                if let start = frame.carHonks[car.id],
                   let progress = CityWorldSimulation.eventProgress(since: start, duration: CityWorldSimulation.carHonkDuration, at: date) {
                    enqueueHonk(queue: &queue, id: car.id, x: car.x, y: car.y, alongX: car.alongX,
                                progress: progress, surfaceZ: car.surfaceZ)
                }
            }
        }

        if let gate = scape.worksGate {
            enqueueWorksEntrance(queue: &queue, gate: gate, camera: camera, band: band,
                                 sample: sample, lighting: lighting, visibleRect: plan.visibleRect)
        }

        let ferry = frame.vehicles.ferry
        enqueueVoxelWaterfront(queue: &queue, visibleRect: plan.visibleRect, lighting: lighting,
                               ferryDocked: ferry.isDocked)
        let ferryBounds = ferryVisualBounds(for: ferry)
        let ferryVisible = plan.visibleRect.intersects(ferryBounds.insetBy(dx: -24, dy: -22))
        if ferryVisible {
            enqueueVoxelFerry(queue: &queue, ferry: ferry, crew: boatCrew, bounds: ferryBounds, load: CGFloat(vitals.allocationFraction),
                              horn: frame.ferryHorn, celebration: frame.directives.celebrationPulse,
                              celebrationElapsed: frame.directives.celebrationElapsed, date: date, sample: sample, lighting: lighting)
        } 

        let creatureTime = date.timeIntervalSinceReferenceDate
        let history = CityCreaturePresentation.forLayout(staticPaths.agentLayoutID)
        history.updateKaiju(pose: kaiju, now: creatureTime, still: reduceMotion)
        drawKaijuStride(context: &context, history: history, now: creatureTime, visible: plan.visibleRect)
        enqueueForestFlock(queue: &queue, directives: frame.directives, history: history,
                           now: creatureTime, visible: plan.visibleRect)
        let kaijuBox = CityVoxelKaiju.worldBox(kaiju, still: reduceMotion)
        let kaijuBounds = kaijuBox.projectedBounds
        let roar = kaiju.state == .roarSalute
        let kaijuCull = kaijuBounds.insetBy(dx: kaiju.skyBeam > 0 ? -230 : roar ? -100 : 0,
                                            dy: kaiju.skyBeam > 0 ? -390 : roar ? -110 : 0)
        if plan.visibleRect.intersects(kaijuCull) {
            queue.shadows.add { ctx in caster.drawVoxelKaiju(context: &ctx, pose: kaiju) }
            let entity = CitySceneEntity(id: "kaiju", anchor: .init(x: kaiju.x, y: kaiju.y, z: 0),
                                         sortKey: kaiju.x + kaiju.y, box: kaijuBox, screenBounds: kaijuBounds, hitTarget: .kaiju)
            queue.enqueue(entity) { ctx in
                drawVoxelKaiju(context: &ctx, pose: kaiju, hitSink: hitSink, hit: entity)
            }
        }
        let ufoBox = CityVoxelAerial.ufoBox(ufo)
        let ufoBounds = CityVoxelAerial.ufoProjectedBounds(ufo)
        queue.shadows.add { ctx in
            drawFlightShadow(context: &ctx, caster: caster, lighting: lighting, visible: plan.visibleRect,
                             x: ufo.x, y: ufo.y, altitude: ufo.altitude, key: "ufo-voxel-hull", build: CityVoxelAerial.ufoHull)
        }
        let beamBox = CityWorldBox.around(x: ufo.x, y: ufo.y, radius: 1.1, z0: 0, z1: max(1, ufoBox.minZ))
        if ufo.beam > 0, plan.visibleRect.intersects(beamBox.projectedBounds.insetBy(dx: -50, dy: -12)) {
            queue.enqueue(.init(id: "ufo-beam", anchor: .init(x: ufo.x, y: ufo.y, z: 0),
                                sortKey: ufo.x + ufo.y, box: beamBox)) { ctx in
                drawUFOBeam(context: &ctx, event: ufo, sample: sample, band: band)
            }
        }
        if plan.visibleRect.intersects(ufoBounds) {
            queue.enqueue(.init(id: "ufo-hull", layer: .aerial, anchor: .init(x: ufo.x, y: ufo.y, z: ufo.altitude),
                                sortKey: ufo.x + ufo.y, box: ufoBox, screenBounds: ufoBounds, hitTarget: .ufo,
                                minimumHitRadius: 6)) { ctx in
                drawUFOHull(context: &ctx, event: ufo, date: date, sample: sample)
            }
        }

        let center = frame.fantasy.golem.center
        let titanZ = CityVoxelGolemTerrace.deckZ
        let titanAnchor = IsoProjection.project(center.x, center.y, titanZ)
        let wink = frame.titanWinkUntil.flatMap {
            CityWorldSimulation.eventProgress(since: $0.addingTimeInterval(-3.5), duration: 3.5, at: date)
        }
        let titanWake = wink == nil ? frame.titanWake : 1
        let titan = CityVoxelTitan(wake: titanWake, load: frame.titanLoad, winking: wink != nil, date: date, reduceMotion: reduceMotion)
        let titanBounds = titan.projectedBounds(at: titanAnchor)
        let titanBox = titan.worldBox(at: center, surfaceZ: titanZ)
        let reach = CityLighting.castShadowMargin(height: titanBox.maxZ)
        let titanVisible = plan.visibleRect.intersects(titanBounds.insetBy(dx: -reach.width, dy: -reach.height))
        enqueueGolemDeck(queue: &queue, caster: caster, center: center, visible: plan.visibleRect)
        if titanVisible {
            queue.shadows.add(on: CityVoxelGolemTerrace.receiverID) { ctx in
                caster.drawVoxelShadow(context: &ctx, key: titan.key, at: titanAnchor, angle: CityVoxelTitan.angle,
                                       scale: CityVoxelTitan.scale) { titan.stack() }
            }
            queue.shadows.add { ctx in
                let elevation = Int((titanZ * CityScale.groundTexelsPerWorldUnit / CityVoxelTitan.scale).rounded())
                var cast = ctx
                cast.opacity *= lighting.shadowOpacity
                caster.drawVoxelShadow(context: &cast, key: titan.key, at: IsoProjection.project(center.x, center.y),
                                       angle: CityVoxelTitan.angle, scale: CityVoxelTitan.scale,
                                       elevation: elevation, layer: .opaqueCast) { titan.stack() }
            }
            let hit = CitySceneEntity(id: "titan", anchor: .init(x: titanBox.maxX, y: titanBox.maxY, z: titanZ),
                                      sortKey: titanBox.maxX + titanBox.maxY, box: titanBox,
                                      screenBounds: titanBounds, hitTarget: .titan)
            let gaze = CityTitanGaze.target(hover: hoverPoint.map(camera.invert), busyCPU: frame.titanWatchPoint,
                                           ufo: ufo, kaiju: kaiju, seconds: fxTime)
            queue.add(box: titanBox, screenBounds: titanBounds, priority: hit.sortKey) { ctx in
                drawVoxelTitan(context: &ctx, titan: titan, at: titanAnchor, surfaceZ: titanZ,
                               wake: titanWake, gazeTarget: gaze, hitSink: hitSink, hit: hit)
                guard let wink else { return }
                let head = titan.headSocket(at: titanAnchor)
                drawEmoteBubble(key: "emote.spark", context: &ctx, at: head, aboveWorldHeight: 2,
                                date: date, sample: sample, scaleMultiplier: 1.5)
                let canopy = CityVoxelTitan.shoulderCanopy(at: titanAnchor, wake: titanWake, winking: true)
                drawTitanFallingLeaves(context: &ctx, from: canopy, progress: wink, sample: sample)
                CityWeatherFX.drawHeartBurst(context: &ctx, at: head, progress: wink)
            }
        }

        if frame.policy.balloonsFlying {
            let balloon = frame.balloon
            let anchor = Self.balloonAnchor(model: balloon, bounds: bounds)
            let phase = CityVoxelAerial.balloonFrame(at: date, burner: balloon.burner, reduceMotion: reduceMotion)
            let box = CityVoxelAerial.balloonBox(x: anchor.x, y: anchor.y, altitude: anchor.z, frame: phase)
            let key = "balloon-voxel-\(phase)"
            queue.shadows.add { ctx in
                drawFlightShadow(context: &ctx, caster: caster, lighting: lighting, visible: plan.visibleRect,
                                 x: anchor.x, y: anchor.y, altitude: anchor.z, key: key) { CityVoxelAerial.balloon(frame: phase) }
            }
            if plan.visibleRect.intersects(box.projectedBounds.insetBy(dx: -64, dy: -64)) {
                queue.enqueue(.init(id: "balloon", layer: .aerial, anchor: anchor, sortKey: anchor.x + anchor.y,
                                    box: box, hitTarget: .balloon, minimumHitRadius: 6)) { ctx in
                    drawVoxelBalloon(context: &ctx, balloon: balloon, anchor: anchor, phase: phase, date: date, sample: sample)
                }
            }
        }
        drawDirectorGroundEvents(context: &context, frame: frame, date: date, sample: sample)
        enqueueDirectorEvents(queue: &queue, frame: frame, date: date, sample: sample, band: band)
        enqueueFantasy(queue: &queue, context: &context, caster: caster, frame: frame, plan: plan, date: date,
                       sample: sample, titanAnchor: titanAnchor, titanWake: titanWake, titanWinking: wink != nil,
                       titanVisible: titanVisible, creatureHistory: history, hitSink: hitSink)

        // Row 21: Birds
        // Moonlit gulls go slate instead of glowing paper-white.
        let birdStartle = reduceMotion ? 0 : Self.panicWave(elapsed: frame.directives.panicElapsed, duration: 4)
        for (birdIndex, bird) in CityWorldDirector.birds(
            date: date, reduceMotion: reduceMotion, active: frame.policy.birdsActive
        ).enumerated() {
            let origin = bird.origin(in: bounds)
            let panic = birdStartle > 0 ? Self.wildlifePanic(at: origin, sources: frame.directives.panicSources, radius: 115) : nil
            let kick = birdStartle * (panic?.strength ?? 0)
            let heading = panic.map { $0.heading + (CGFloat(birdIndex) - 2) * 0.21 } ?? 0
            let wx = panic == nil ? origin.x : origin.x + cos(heading) * kick * 13
            let wy = panic == nil ? origin.y : origin.y + sin(heading) * kick * 13
            let z = bird.z + kick * (4 + CGFloat(birdIndex % 3))
            let flapPhase = bird.flapPhase + Double(kick) * 2
            let point = IsoProjection.project(wx, wy, z)
            guard plan.visibleRect.insetBy(dx: -2, dy: -2).contains(point) else { continue }
            queue.enqueue(
                CitySceneEntity(
                    id: "bird-\(birdIndex)",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: wx, y: wy, z: z),
                    sortKey: IsoProjection.sortKey(x: wx, y: wy),
                    screenBounds: nil
                )
            ) { ctx in
                var context = ctx
                let beat = Int((flapPhase * (2 / Double.pi)).rounded(.down)) & 3
                let angle = CityVoxelStack.angleStep(heading: heading)
                drawVoxel(context: &context, key: CityVoxelFantasy.dragonSwiftKey(beat: beat),
                          at: point, angle: angle, surfaceZ: z, scale: CityVoxelFantasy.dragonSwiftScale, nearbyLights: false) {
                    CityVoxelFantasy.dragonSwift(beat: beat)
                }
                return
            }
        }
        
        var surface = context
        surface.clip(to: staticPaths.ground)
        let casts = queue.shadows
        let plate = retained
        voxelFrame.drawGround(in: &surface, footprint: bounds, canyon: staticPaths.canyon) { ink in
            if let plate {
                plate.drawCasts(in: &ink)
                var pavement = groundReceiver(ink, chasm: chasm)
                casts.drawGround(in: &pavement)
            } else {
                staticShadows(&ink, shadows: casts)
            }
        }
        retained?.composite(in: &context, queue: &queue, sink: hitSink)
        if let canyon = staticPaths.canyon {
            drawChasmMist(context: &context, canyon: canyon, visibleRect: plan.visibleRect, sample: sample, travel: frame.cloudTravel)
        }
        drawVoxelBridgeSpan(context: &context, visibleRect: plan.visibleRect)
        // The raised crossing receives its actors' shadows before drawing them.
        var bridgeSurface = context
        bridgeSurface.clip(to: staticPaths.bridgeTop)
        queue.shadows.drawSurface(CityBridgeArtwork.receiverID, in: &bridgeSurface)
        queue.draw(context: &context, hitSink: hitSink, drawGroundShadows: false)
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
        if frame.fantasy.doomsday {
            CityFantasyFX.drawEmberFall(context: &overlayContext, size: size, time: fxTime)
        }
        CityFrameProfiler.stop(.skyFX, skyStart)
        let labelsStart = CityFrameProfiler.start()
        defer { CityFrameProfiler.stop(.labels, labelsStart) }

        let titanLabelExclusion = CGRect(origin: camera.apply(titanBounds.origin),
                                         size: .init(width: titanBounds.width * camera.scale,
                                                     height: titanBounds.height * camera.scale)).insetBy(dx: -8, dy: -8)
        let routeStops = route.map { routeStops(for: $0, camera: camera) } ?? []
        let pennants = routePennants(context: overlayContext, stops: routeStops)
        drawRouteStakes(context: &overlayContext, stops: routeStops)
        var exclusions = pennants.map(\.reach)
        if band != .province, refreshState != .unavailable, let hitSink, hitSink.hasLocatorCandidates {
            exclusions.append(contentsOf: drawTelemetryLocators(context: &overlayContext, sink: hitSink,
                                                                 size: size, avoiding: tooltipHUD + exclusions))
        }
        exclusions.append(titanLabelExclusion)
        if let king = frame.fantasy.yellowKing {
            let foot = camera.apply(IsoProjection.project(king.x, king.y, king.z))
            let height = (CityVoxelEldritch.yellowSignLift + CityVoxelEldritch.yellowSignHeight + 0.2)
                * IsoProjection.fz * camera.scale
            let radius = 2.3 * IsoProjection.s * camera.scale
            exclusions.append(CGRect(x: foot.x - radius, y: foot.y - height, width: 2 * radius,
                                     height: height).insetBy(dx: -6, dy: -8))
        }
        if let dragon = frame.fantasy.dragon {
            let rect = CityDragonScene.bounds(at: IsoProjection.project(dragon.x, dragon.y, dragon.z),
                                              angle: CityVoxelStack.angleStep(heading: dragon.heading))
            exclusions.append(CGRect(origin: camera.apply(rect.origin),
                                     size: CGSize(width: rect.width * camera.scale, height: rect.height * camera.scale)))
        }
        drawLabels(
            overlayContext: &overlayContext,
            plots: plan.onscreenPlots,
            scale: camera.scale,
            camera: camera,
            band: band,
            palette: palette,
            visibleRect: plan.viewport,
            exclusionRects: exclusions
        )
        drawRoutePennants(context: &overlayContext, pennants: pennants)
        if let selectedPlotID, let selectedPlot = scape.plots.first(where: { $0.id == selectedPlotID }) {
            drawSelectionOutline(context: &context, plot: selectedPlot)
        }
        drawFreshnessOverlay(context: &overlayContext, size: size, state: refreshState, date: date)
        guard refreshState != .unavailable else { return }
        let bubbleOpacity = bubble.map { CityBubbleTiming.opacity(shownAt: $0.shownAt, now: date) } ?? 0
        if let hoverPoint, !tooltipHUD.contains(where: { $0.contains(hoverPoint) }),
           let entity = hitSink?.entity(at: hoverPoint), let target = entity.hitTarget,
           bubbleOpacity == 0 || bubble?.target != target || bubble?.entityID != entity.id,
           let text = CityWhyText.text(for: target, frame: frame, scape: scape, band: band) {
            drawWhyBubble(context: &overlayContext, text: text, at: hoverPoint, size: size, avoiding: tooltipHUD)
        } else if let bubble, bubbleOpacity > 0,
                  let anchor = hitSink?.bubbleAnchor(for: bubble.target, entityID: bubble.entityID,
                                                    viewport: CGRect(origin: .zero, size: size)),
                  let text = CityWhyText.text(for: bubble.target, frame: frame, scape: scape, band: band) {
            drawWhyBubble(context: &overlayContext, text: text, at: anchor,
                          size: size, avoiding: tooltipHUD, opacity: bubbleOpacity, pointer: true)
        }
    }

    // MARK: - Shared drawing primitives

    /// Outline ink that darkens with the hour, so edges never glow as a
    /// lighter plum halo against moonlit surfaces.
    func outlineInk(_ sample: CityPalette.Sample) -> Color {
        nightified(CalmCityStyle.ink, sample: sample).opacity(0.66)
    }

    nonisolated static func mixed(_ lower: RGB, _ upper: RGB, _ amount: Double) -> RGB {
        RGB.mix(lower, upper, amount)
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




    private func enqueueExitPuff(plot: CityPlot, progress: Double, hazard: Bool,
                                 reduceMotion: Bool, queue: inout CityLiveQueue) {
        let x = plot.x + plot.w * 0.82
        let y = plot.y + plot.d * 0.84
        let t = reduceMotion ? 0.32 : progress
        let fade = reduceMotion ? 0.72 : min(1, progress * 12) * (1 - progress)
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
                var wisp = Path()
                CityFantasyFX.addBillow(&wisp, p, r / CityFantasyFX.texel)
                context.fill(wisp, with: .color((i.isMultiple(of: 2) ? light : base).opacity(fade * 0.9)))
            }
        }
    }

    // MARK: - Stable hash

    nonisolated static func byteHash(_ value: String) -> Int {
        value.utf8.reduce(2_166_136_261) { ($0 ^ Int($1)) &* 16_777_619 }
    }

}

extension CityRenderer {
    /// Plaza fountains and balloon carts, at the slab height their
    /// loiterers stand on.
    func enqueuePlazas(queue: inout CityLiveQueue, plan: CityRenderPlan, band: ZoomBand, vitals: ClusterVitals,
                       sample: CityPalette.Sample, date: Date, opacity actorOpacity: Double, celebration: Double = 0) {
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
                queue.shadows.add(on: receiver(x: plaza.x, y: plaza.y, z: baseZ, plan: plan)) { ctx in
                    var shadow = ctx
                    shadow.opacity *= actorOpacity
                    caster.drawVoxelFountain(context: &shadow, at: fountainPt, surfaceZ: baseZ, frame: 0, sample: sample)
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
                        screenBounds: bounds
                    )
                ) { [self] ctx in
                    var context = ctx
                    context.opacity *= actorOpacity
                    let frame = Self.fountainFrame(date: date, speed: fountainSpeed, phase: fountainPhase,
                                                   reduceMotion: reduceMotion)
                    drawVoxelFountain(context: &context, at: fountainPt, surfaceZ: baseZ, frame: frame, sample: sample)
                    return
                }
            }
            let cartX = plaza.cart.x
            let cartY = plaza.cart.y
            let cart = CityScale.Prop.cart
            let cartFoot = IsoProjection.project(cartX, cartY, baseZ)
            guard visible.contains(cartFoot) else { continue }
            let cartAngle = Self.cartAngle(plazaIndex: plazaIndex)
            let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            let bounce = reduceMotion || celebration == 0 ? 0
                : Int((celebration * (0.5 + 0.5 * sin(time * 7 + Double(plazaIndex) * 0.9)) * 6).rounded())
            queue.shadows.add(on: receiver(x: cartX, y: cartY, z: baseZ, plan: plan)) { ctx in
                var shadow = ctx
                shadow.opacity *= actorOpacity
                caster.drawVoxelCart(context: &shadow, at: cartFoot, angle: cartAngle, surfaceZ: baseZ,
                                     frame: 0, sample: sample)
            }
            let cartBox = CityWorldBox.around(x: cartX, y: cartY, radius: CityPlaza.cartRadius, z0: baseZ, z1: baseZ + cart.height)
            let bounds = cartBox.projectedBounds
            queue.enqueue(
                CitySceneEntity(
                    id: "plaza-cart-\(plazaIndex)",
                    layer: .world,
                    anchor: CityWorldAnchor(x: cartX, y: cartY, z: baseZ),
                    sortKey: IsoProjection.sortKey(x: cartX, y: cartY),
                    box: cartBox,
                    screenBounds: bounds
                )
            ) { [self] ctx in
                var context = ctx
                context.opacity *= actorOpacity
                let frame = reduceMotion ? 0 : Int(time * 2.2 + Double(plazaIndex)) & 3
                drawVoxelCart(context: &context, at: cartFoot, angle: cartAngle, surfaceZ: baseZ,
                              frame: frame, sample: sample, bounce: bounce)
                return
            }
        }
    }
}

/// Immutable handoff from the clocked world to one renderer pass.
struct CityFrameState {
    let vitals: ClusterVitals
    let mood: ClusterMood
    let policy: CityWorldPolicy
    let cloudTravel: Double
    let identity: ClusterIdentity
    let telemetry: GPUTelemetrySnapshot
    let agents: [CityAgentFrame]
    let vehicles: CityVehicleFrame
    let buildingPlans: [BuildingID: BuildingPlan]
    let occupiedRooms: Set<RoomID>
    let sitePoses: [String: SitePose]
    let ruinAprons: [CGRect]
    let roadCondition: CityRoadCondition?
    let rowboat: CityWatercraftCrew.RowboatPose?
    let campground: CityCampgroundQueue
    let campfireStokes: [Int: Date]
    let ferryHorn: Date?
    let cpuPending: [PendingJob]
    let construction: [String: CityWorldSimulation.DensityTransition]
    let corgiLeapingPlotIDs: Set<String>
    let titanWake: Double
    let titanLoad: Double
    let titanReasonText: String
    let titanWatchPoint: CGPoint?
    let directives: CityWorldDirectives
    var kaiju: CityWorldDirector.KaijuPose { directives.kaiju }
    var ufo: CityWorldDirector.UFOEvent { directives.ufo }
    var balloon: CityWorldDirector.Balloon { directives.balloon }

    var kaijuReasonText: String { kaiju.reasonText }
    var ufoReasonText: String { ufo.reasonText }
    let titanWinkUntil: Date?
    let celebrationsByPlot: [String: Date]
    let gentlePuffsByPlot: [String: Date]
    let hazardSighsByPlot: [String: Date]
    let recentEvents: [StampedWorldEvent]
    let eventSerial: Int
    let arrivalsByPlot: [String: Date]
    let statusRingsByPlot: [String: CityWorldSimulation.StatusRing]
    let plotPulseByPlot: [String: Date]
    let leafBursts: [CityWorldSimulation.LeafBurst]
    let carHonks: [String: Date]
    let lightningFlashOverride: Double?
    /// Visible runtime era per plot id (civic islands included).
    let runtimeEras: [String: CityRuntimeEra]
    /// Festival string-light strength (0...1) per plot id; absent means dark.
    let festivalLights: [String: Double]
    var fantasy: CityFantasyFrame { directives.fantasy }
    var riverAvoidance: CityRiverAvoidance? { directives.riverAvoidance }

    func runtimeEra(plotID: String) -> CityRuntimeEra { runtimeEras[plotID] ?? .idle }

    var riverTempo: Double { 1 + 1.2 * vitals.allocationFraction }

    func campgroundState(index: Int, center: CGPoint, seed: Int, date: Date,
                         reduceMotion: Bool) -> CityCampgroundState {
        CityCampgroundState(queue: campground, center: center, seed: seed, policy: policy,
                            date: date, stokedAt: campfireStokes[index], reduceMotion: reduceMotion)
    }

    func lightningFlash(time: TimeInterval, reduceMotion: Bool) -> Double {
        guard !reduceMotion else { return 0 }
        return lightningFlashOverride ?? CityWeatherFX.lightningFlash(time: time, tier: mood.tier, reduceMotion: false)
    }
}

struct ClusterVitals: Equatable, Sendable {
    /// Share allocated among GPUs with known availability.
    var allocationFraction: Double = 0
    var runningJobs: Int = 0
    var pendingJobs: Int = 0
    var busiestPlotID: String?
    var busiestAnchor: CGPoint?
    var busiestJobPressure: Double = 0
    /// GPU slots with known availability, and how many of them are allocated.
    var totalGPUs = 0
    var usedGPUs = 0

    static func build(scape: CityScape, pendingCount: Int) -> Self {
        var vitals = Self(pendingJobs: pendingCount)
        var total = 0
        var used = 0
        vitals.runningJobs = Set(scape.blocks.lazy.filter { $0.node.kind != .cpu }.flatMap { $0.node.jobs.map(\.id) }).count
        var bestCount = 0
        for plot in scape.plots where !plot.isCivic {
            if plot.mode == .vacant { total += 1 }
            guard plot.mode == .lit || plot.mode == .half else { continue }
            total += 1
            used += 1
            let jobs = plot.node.jobs.count
            guard jobs > 0, jobs >= bestCount else { continue }
            let pressure = CityWindows.runningJobPressure(for: plot.node)
            guard jobs > bestCount || pressure > vitals.busiestJobPressure else { continue }
            bestCount = jobs
            vitals.busiestPlotID = plot.id
            vitals.busiestAnchor = CGPoint(x: plot.x + plot.w / 2, y: plot.y + plot.d / 2)
            vitals.busiestJobPressure = pressure
        }
        vitals.totalGPUs = total
        vitals.usedGPUs = used
        if total > 0 { vitals.allocationFraction = Double(used) / Double(total) }
        return vitals
    }
}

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
    /// Supersets of the above whose cast sun shadows reach the culling rect.
    /// Only their ground shadows paint; bodies come from the visible lists.
    let shadowForest: [Tree]
    let shadowProps: [CityPlacementPlan.Prop]
    let band: ZoomBand
    let lifeScale: CityRenderer.LifeScale

    /// Crown radius (170 texels, rounded out to five units) plus the
    /// receiver's extent. A tower south of the source can rise into view.
    nonisolated static func lightBounds(for bounds: CGRect) -> CGRect {
        let reach = (5 + CGFloat(CityVoxelFrame.maximumReceiverExtent)) * CGFloat(2).squareRoot()
        let rise = (CityRenderer.maxBuildingWorldHeight + 4) * IsoProjection.fz
        var lit = bounds.insetBy(dx: -reach * IsoProjection.s, dy: -reach * IsoProjection.fy)
        lit.origin.y -= rise
        lit.size.height += rise
        return lit
    }

    init(
        scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        camera: CityCamera,
        size: CGSize,
        band: ZoomBand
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
        self.shadowForest = staticPaths.forestShadowIndices(intersecting: visibleRect).map { staticPaths.forest[$0] }
        self.shadowProps = staticPaths.propShadowIndices(intersecting: visibleRect).map { staticPaths.placement.props[$0] }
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

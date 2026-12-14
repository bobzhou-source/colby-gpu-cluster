import AppKit
import SwiftUI

extension CityRenderer {
    struct LifeScale {
        let smokeRadius: CGFloat
        let fireworkRadius: CGFloat
    }


    enum ActorRole: String {
        case researcher
        case own
        case agent
        case shopper
    }

    enum ActorActionState: String, Sendable, Equatable {
        case walk
        case idle
        case sit
        case work
        case wait
        case cheer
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
                if renderStyle == .voxel {
                    CityPixelGrid.effect.addPolyline(&path, corners, closed: true, dash: 6, gap: 3)
                    context.fill(path, with: .color(status.pigment.color.opacity(0.85 * fade)))
                } else {
                    path.addLines(corners)
                    path.closeSubpath()
                    context.stroke(path, with: .color(status.pigment.color.opacity(0.85 * fade)), lineWidth: 1.6)
                    context.fill(path, with: .color(status.pigment.color.opacity(0.10 * fade)))
                }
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
        CityWeatherFX.drawCloudShadows(shadows, in: &context, sample: sample)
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
            guard voxelFrame != nil, freeing || reserved,
                  let site = staticPaths.placement.telemetryFrontages[plot.id] else { continue }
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
        var islandTops: [(plot: CityPlot, top: CGPoint, load: Double)] = []
        for plot in plan.visiblePlots {
            guard !power.brownout(plot.id) else { continue }
            if plot.isCivic {
                guard renderStyle == .sprites else { continue }
                let load = mood.cpuLoadByPlotID[plot.id] ?? 0
                let pose = sitePose(for: plot)
                guard pose.powered else { continue }
                let floatZ = pose.lift
                let cx = plot.x + plot.w * 0.5
                let cy = plot.y + plot.d * 0.5
                guard ruinTier(for: plot)?.dark != true else { continue }
                islandTops.append((plot, IsoProjection.project(cx, cy, floatZ + 2.4), load))
                let crystalX = plot.x + plot.w - 1.2
                let crystalY = plot.y + plot.d - 1.2
                let era = runtimeEra(for: plot)
                queue.add(
                    box: .around(x: crystalX, y: crystalY, radius: 0.4, z0: floatZ + 1.0, z1: floatZ + 2.6),
                    screenBounds: nil,
                    priority: plot.x + plot.y + 0.05
                ) { ctx in
                    CityWeatherFX.drawIslandCrystalGlow(
                        context: &ctx,
                        at: IsoProjection.project(crystalX, crystalY, floatZ + 1.4),
                        load: load,
                        time: time,
                        era: era
                    )
                }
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
            guard cooling || failure != nil || (tier == nil && node.hasOwnJob && voxelFrame == nil) else { continue }
            guard let tower = eraHost(for: plot) ?? visiblePavilions(for: plot).first else { continue }
            let height = min(tower.h, Self.maxBuildingWorldHeight)
            let voxelRoof = voxelFrame != nil ? CityVoxelBuildings.roofAnchor(plot: plot, building: tower) : nil
            let roofBase = voxelRoof ?? CityWorldAnchor(
                x: plot.x + tower.ox + tower.bw * 0.5,
                y: plot.y + tower.oy + tower.bd * 0.5,
                z: CityScale.plotSlabHeight + height + 0.5
            )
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
                if tier == nil && node.hasOwnJob && voxelFrame == nil {
                    CityWeatherFX.drawOwnBeacon(
                        context: &ctx,
                        roofTop: roof,
                        time: time,
                        sample: sample,
                        reduceMotion: reduceMotion
                    )
                }
            }
        }
        // Voxel links represent real shared jobs, not the nearest island.
        guard !islandTops.isEmpty, mood.tier < .surge else { return }
        // Data packets arc from the nearest sky island to each busy tower.
        // Streams link on-screen islands and towers; the culling margin's
        // extra plots only draw, they never re-route a stream.
        let onscreenIDs = Set(plan.onscreenPlots.lazy.map(\.id))
        islandTops.removeAll { !onscreenIDs.contains($0.plot.id) }
        guard !islandTops.isEmpty else { return }
        var streams = 0
        for plotID in mood.activePlotIDs {
            guard streams < 8,
                  let node = mood.nodesByPlotID[plotID],
                  let plot = plan.onscreenPlots.first(where: { $0.id == plotID }),
                  let tower = eraHost(for: plot)
            else { continue }
            let roof = CityWorldAnchor(
                x: plot.x + tower.ox + tower.bw * 0.5,
                y: plot.y + tower.oy + tower.bd * 0.5,
                z: CityScale.plotSlabHeight + min(tower.h, Self.maxBuildingWorldHeight) + 0.6
            )
            let target = IsoProjection.project(roof.x, roof.y, roof.z)
            guard let island = islandTops.min(by: {
                hypot($0.top.x - target.x, $0.top.y - target.y) < hypot($1.top.x - target.x, $1.top.y - target.y)
            }) else { continue }
            streams += 1
            let hue = node.hasOwnJob ? CalmCityStyle.marigold : CalmCityStyle.water
            queue.enqueue(
                CitySceneEntity(
                    id: "data-packets-\(plotID)",
                    layer: .aerial,
                    anchor: CityWorldAnchor(x: plot.x, y: plot.y, z: 24),
                    sortKey: IsoProjection.sortKey(x: plot.x, y: plot.y)
                )
            ) { ctx in
                CityWeatherFX.drawDataPacketStream(
                    context: &ctx,
                    from: island.top,
                    roofPeak: target,
                    time: time,
                    intensity: max(0.25, node.load),
                    hue: hue
                )
            }
        }
    }

    private static let umbrellaCanopies: [RGB] = [
        CalmCityStyle.coral, CalmCityStyle.marigold, CalmCityStyle.water, CalmCityStyle.blossom, CalmCityStyle.leaf,
    ]

    /// One depth item for each outside citizen, whether on a route or
    /// at an activity, with its actual animation pose and world anchor.
    func enqueueAgents(
        queue: inout CityLiveQueue,
        frames: [CityAgentFrame],
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        date: Date,
        policy: CityWorldPolicy,
        lod: CityDetailLevel? = nil
    ) {
        let visible = plan.visibleRect.insetBy(dx: -12, dy: -16)
        let lighting = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm)
        let caster = shadowPainter(lighting)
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
            let visualBounds: CGRect?
            let actorHeight: CGFloat
            let extent: CGFloat
            let draw: CityLiveDraw
            if let voxelFrame {
                let actor = CityVoxelActors(agent: frame, field: voxelFrame, reduceMotion: reduceMotion)
                let cradle = frame.scaffoldLift
                if let cradle {
                    voxelFrame.occupiedHoists[cradle.shaft] = cradle
                    extent = max(cradle.deck.width, cradle.deck.height) / 2
                    actorHeight = CityScale.world(CityVoxelProps.hoistHeadroom)
                    visualBounds = CityWorldBox.around(x: frame.x, y: frame.y, radius: extent,
                                                       z0: frame.z - CityScale.world(4), z1: frame.z + actorHeight).projectedBounds
                } else {
                    visualBounds = actor.bounds(at: foot)
                    actorHeight = actor.height
                    extent = switch frame.state {
                    case _ where frame.archetype == .corgi: CityScale.corgiLength / 2
                    case .shambleZombie: CityScale.world(13)
                    case .workRepair, .repair, .studyInspect: CityScale.world(9)
                    default: CityScale.humanShoulder / 2
                    }
                }
                if !elevated {
                    queue.shadows.add(on: id) { ctx in
                        caster.drawVoxelActor(actor, context: &ctx, at: foot, date: date, sample: sample,
                                              surfaceZ: floorZ, lift: lift, opacity: opacity)
                    }
                }
                draw = { [self] ctx in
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
                                       surfaceZ: frame.z, opacity: opacity, emote: emote, phase: frame.animationPhase)
                    }
                    Self.drawAgentEffect(frame.effect, in: &ctx, at: foot, seed: frame.appearanceSeed, opacity: opacity)
                }
            } else {
                let sprite = CityAgentSystem.spriteCandidates(archetype: frame.archetype, state: frame.state, heading: frame.heading)
                let isCorgi = frame.archetype == .corgi
                let key = spriteAtlas.firstAvailableKey(isCorgi ? sprite.candidates.filter { $0.hasPrefix("prop.corgi") } : sprite.candidates)
                let time = date.timeIntervalSinceReferenceDate
                let leap = isCorgi && frame.state == .cheer && !reduceMotion ? CityScale.world(5) * CGFloat(abs(sin(time * 7.5))) : 0
                let bodyAnchor = isCorgi ? IsoProjection.project(frame.x, frame.y, frame.z + leap) : foot
                visualBounds = key.flatMap { spriteAtlas.projectedSpriteBounds(key: $0, at: bodyAnchor, flipX: sprite.flipX) }
                let bodyHeight = isCorgi ? CityScale.corgiHeight : sprite.wantsUmbrellaOverlay || frame.state == .umbrellaWalk
                    ? CityScale.umbrellaHeight : frame.state == .sit ? CityScale.humanSittingHeight : CityScale.humanHeight
                actorHeight = bodyHeight + leap
                extent = isCorgi ? CityScale.corgiLength / 2 : CityScale.humanShoulder / 2
                if !elevated {
                    queue.shadows.add(on: id) { ctx in
                        Self.roundShadow(in: &ctx, at: IsoProjection.project(frame.x, frame.y, floorZ),
                                         radius: isCorgi ? CityScale.corgiWidth / 2 : CityScale.humanShoulder / 2,
                                         height: bodyHeight, lighting: lighting, jump: lift + leap, opacity: opacity)
                    }
                }
                draw = { [self] ctx in
                    var canvas = ctx
                    canvas.opacity *= opacity
                    drawAgent(frame, context: &canvas, foot: foot, at: bodyAnchor, sprite: sprite, key: key, sample: sample,
                              date: date, emote: emote)
                    Self.drawAgentEffect(frame.effect, in: &ctx, at: foot, seed: frame.appearanceSeed, opacity: opacity)
                }
            }
            queue.enqueue(
                CitySceneEntity(
                    id: "agent-\(frame.id)",
                    layer: frame.afloat ? .aerial : .world,
                    anchor: CityWorldAnchor(x: frame.x, y: frame.y, z: frame.z),
                    sortKey: IsoProjection.sortKey(x: frame.x, y: frame.y),
                    box: .around(x: frame.x, y: frame.y,
                                 radius: extent, z0: frame.z, z1: frame.z + actorHeight),
                    screenBounds: visualBounds,
                    projectedVisualBounds: visualBounds,
                    hitTarget: .agent(frame.id),
                    minimumHitRadius: 8
                ),
                draw: draw
            )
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

    private func drawAgent(
        _ frame: CityAgentFrame,
        context: inout GraphicsContext,
        foot: CGPoint,
        at point: CGPoint,
        sprite: CityAgentSprite,
        key: String?,
        sample: CityPalette.Sample,
        date: Date,
        emote: String?
    ) {
        let time = date.timeIntervalSinceReferenceDate
        let tempo: Double = switch frame.state {
        case .hurry, .sprintPanic: 1.7
        case .shambleZombie: 0.6
        case .umbrellaWalk: 1.2
        case .cheer: 1.6
        default: 1.0
        }
        if frame.archetype == .corgi {
            if let key,
               spriteAtlas.drawAnySprite(
                   key: key,
                   context: &context,
                   at: point,
                   flipX: sprite.flipX,
                   time: time,
                   phaseOffset: frame.animationPhase,
                   speedMultiplier: frame.speed > 0 ? 2.0 : 1.0,
                   reduceMotion: reduceMotion,
                   sample: sample,
                   litFraction: 0
               ) {
            } else {
                drawOutlinedVoxelBox(
                    context: &context, at: point, w: CityScale.corgiLength, d: CityScale.corgiWidth, h: CityScale.corgiHeight, z0: 0,
                    top: nightColor(214, 150, 84, sample: sample),
                    se: nightColor(184, 120, 64, sample: sample),
                    sw: nightColor(150, 98, 52, sample: sample),
                    ink: outlineInk(sample)
                )
            }
            if let emote {
                drawEmoteBubble(key: emote, context: &context, at: point, aboveWorldHeight: CityScale.corgiHeight,
                                date: date, sample: sample, phaseSeed: frame.animationPhase)
            }
            return
        }
        let accent: Color?
        if frame.archetype == .own {
            accent = nil
        } else if frame.activity == .picnic || frame.activity == .ballGame,
                  let plotID = frame.plotID, let scene = staticPaths.placement.activities[plotID] {
            let (west, east) = Self.pairedShirtIndexes(plotID: plotID)
            accent = Self.actorShirtPalette[frame.x < scene.x ? west : east]
        } else {
            accent = Color(hue: frame.accentHue, saturation: 0.55, brightness: 0.86)
        }
        var drewSprite = false
        if let key {
            drewSprite = spriteAtlas.drawAnySprite(
                key: key,
                context: &context,
                at: foot,
                flipX: sprite.flipX,
                time: time,
                phaseOffset: frame.animationPhase,
                speedMultiplier: tempo,
                reduceMotion: reduceMotion,
                sample: sample,
                litFraction: (frame.state == .work || frame.state == .repair || frame.state == .workRepair || frame.state == .cheer) ? 1 : 0.35,
                accentColor: accent
            )
        }
        if !drewSprite {
            let role: ActorRole = switch frame.archetype {
            case .own: .own
            case .courier, .worker: .agent
            case .visitor: .shopper
            default: .researcher
            }
            let action: ActorActionState = switch frame.state {
            case .walk, .umbrellaWalk, .hurry, .sprintPanic, .shambleZombie: .walk
            case .idle, .chat, .carcosaTrance, .barkCorgi: .idle
            case .sit, .cower: .sit
            case .wait: .wait
            case .work, .repair, .workRepair, .studyInspect: .work
            case .cheer, .mutateBurst: .cheer
            }
            let heading: CGSize = switch frame.heading {
            case .se: CGSize(width: 1, height: 0)
            case .sw: CGSize(width: 0, height: 1)
            case .ne: CGSize(width: 0, height: -1)
            case .nw: CGSize(width: -1, height: 0)
            }
            drawBlob(
                context: &context,
                at: foot,
                key: frame.id,
                heading: heading,
                date: date,
                sample: sample,
                shirtColor: accent,
                role: role,
                action: action,
                speedMultiplier: tempo
            )
        }
        if sprite.wantsUmbrellaOverlay && key != "actor.researcher.umbrella" {
            CityWeatherFX.drawPixelUmbrella(
                context: &context,
                headTop: IsoProjection.project(frame.x, frame.y, frame.z + CityScale.umbrellaHeight),
                hue: Self.umbrellaCanopies[min(Self.umbrellaCanopies.count - 1, max(0, Int(frame.accentHue * Double(Self.umbrellaCanopies.count))))]
            )
        }
        if frame.carriesLantern, sample.night >= 0.28 {
            let side: CGFloat = frame.heading.flipX ? -1 : 1
            let swing = reduceMotion ? 0 : CGFloat(sin((time + frame.animationPhase) * 9)) * 0.12
            let x = foot.x + side * (0.7 + swing), y = foot.y - CityScale.world(7) * IsoProjection.fz
            context.fill(Path(ellipseIn: CGRect(x: x - 0.6, y: y - 0.54, width: 1.2, height: 1.08)),
                         with: .color(.orange.opacity(0.3)))
            context.fill(Path(CGRect(x: x - 0.15, y: y - 0.21, width: 0.3, height: 0.42)),
                         with: .color(Color(red: 1, green: 0.76, blue: 0.35)))
        }
        if let emote {
            let height = frame.state == .sit ? CityScale.humanSittingHeight
                : sprite.wantsUmbrellaOverlay || frame.state == .umbrellaWalk ? CityScale.umbrellaHeight : CityScale.humanHeight
            drawEmoteBubble(key: emote, context: &context, at: foot, aboveWorldHeight: height, date: date, sample: sample, phaseSeed: frame.animationPhase)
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
        case .storm: voxelFrame == nil ? 0.20 : 0.045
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
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                         with: .color(CalmCityStyle.paper.color.opacity((1 - life) * (0.50 - 0.22 * sample.night))))
            }
        }
    }

    static func actorSpriteCandidates(role: ActorRole, action: ActorActionState) -> [String] {
        switch (role, action) {
        case (.own, .walk):
            ["actor.own.walk", "actor.researcher.walk"]
        case (.own, .work):
            ["actor.own.work", "actor.researcher.work", "actor.own.walk", "actor.researcher.walk"]
        case (.own, .cheer):
            ["actor.own.cheer", "actor.researcher.cheer", "actor.own.walk", "actor.researcher.walk"]
        case (.own, .idle):
            ["actor.researcher.idle", "actor.own.work", "actor.researcher.walk"]
        case (.own, .sit):
            ["actor.researcher.sit", "actor.own.work", "actor.researcher.walk"]
        case (.own, .wait):
            ["actor.researcher.wait", "actor.own.work", "actor.researcher.walk"]
        case (.agent, .walk):
            ["actor.agent.walk", "actor.researcher.walk"]
        case (.agent, .work):
            ["actor.agent.walk", "actor.researcher.work", "actor.researcher.walk"]
        case (.agent, .idle):
            ["actor.researcher.idle", "actor.agent.walk", "actor.researcher.walk"]
        case (.agent, .sit):
            ["actor.researcher.sit", "actor.agent.walk", "actor.researcher.walk"]
        case (.agent, .wait):
            ["actor.researcher.wait", "actor.agent.walk", "actor.researcher.walk"]
        case (.agent, .cheer):
            ["actor.researcher.cheer", "actor.agent.walk", "actor.researcher.walk"]
        case (.shopper, .walk):
            ["actor.shopper.walk", "actor.researcher.walk"]
        case (.shopper, .idle):
            ["actor.researcher.idle", "actor.shopper.walk", "actor.researcher.walk"]
        case (.shopper, .sit):
            ["actor.researcher.sit", "actor.shopper.walk", "actor.researcher.walk"]
        case (.shopper, .wait):
            ["actor.researcher.wait", "actor.shopper.walk", "actor.researcher.walk"]
        case (.shopper, .work):
            ["actor.researcher.work", "actor.shopper.walk", "actor.researcher.walk"]
        case (.shopper, .cheer):
            ["actor.researcher.cheer", "actor.shopper.walk", "actor.researcher.walk"]
        case (.researcher, .walk):
            ["actor.researcher.walk"]
        case (.researcher, .idle):
            ["actor.researcher.idle", "actor.researcher.walk"]
        case (.researcher, .sit):
            ["actor.researcher.sit", "actor.researcher.walk"]
        case (.researcher, .work):
            ["actor.researcher.work", "actor.researcher.walk"]
        case (.researcher, .wait):
            ["actor.researcher.wait", "actor.researcher.walk"]
        case (.researcher, .cheer):
            ["actor.researcher.cheer", "actor.researcher.walk"]
        }
    }

    /// Jacket colours researchers are recoloured into (see
    /// `CitySpriteAtlas.accentRecolorKeyPrefix`), in hue order: yellow,
    /// green, blue, violet, pink.
    static let actorShirtPalette: [Color] = [
        Color(red: 1, green: 0.82, blue: 0.25),
        Color(red: 0.45, green: 0.78, blue: 0.35),
        Color(red: 0.30, green: 0.52, blue: 0.95),
        Color(red: 0.62, green: 0.42, blue: 0.92),
        Color(red: 1, green: 0.31, blue: 0.63),
    ]

    /// Palette indexes for a paired activity (picnic sitters, ball players):
    /// two or three steps apart around the hue wheel, so the pair never
    /// shares or neighbours a hue; seeded by plot so pairs vary by city.
    static func pairedShirtIndexes(plotID: String) -> (Int, Int) {
        let count = actorShirtPalette.count
        let first = (byteHash("\(plotID)-pair-shirt") & Int.max) % count
        let step = 2 + (byteHash("\(plotID)-pair-step") & Int.max) % 2
        return (first, (first + step) % count)
    }

    private func drawBlob(
        context: inout GraphicsContext,
        at point: CGPoint,
        key: String,
        heading: CGSize,
        date: Date,
        sample: CityPalette.Sample,
        shirtColor: Color?,
        role: ActorRole,
        action: ActorActionState,
        speedMultiplier: Double
    ) {
        let hash = stableByteHash(key)
        let actorKeys = Self.actorSpriteCandidates(role: role, action: action)
        if let actorKey = spriteAtlas.firstAvailableKey(actorKeys) {
            let shirt = shirtColor ?? Self.actorShirtPalette[(hash & Int.max) % Self.actorShirtPalette.count]
            let phaseOffset = Double((hash & Int.max) % 97) / 17
            if spriteAtlas.drawAnySprite(
                key: actorKey,
                context: &context,
                at: point,
                headingRadians: Double(atan2(heading.height, heading.width)),
                flipX: CityRenderPolicies.shouldMirrorBlob(heading: heading),
                time: date.timeIntervalSinceReferenceDate,
                phaseOffset: phaseOffset,
                speedMultiplier: speedMultiplier,
                reduceMotion: reduceMotion,
                sample: sample,
                litFraction: (action == .work || action == .cheer) ? 1.0 : 0.35,
                // The operator's own avatar keeps its authored marigold kit.
                accentColor: role == .own ? nil : shirt
            ) {
                return
            }
        }
        let blink = !reduceMotion
            && (date.timeIntervalSinceReferenceDate + Double(hash % 97) / 9)
                .truncatingRemainder(dividingBy: 3.8) < 0.12
        let heightScale: CGFloat = blink ? 0.90 : 1
        // Fallback figures dim with the hour like the sprite actors do.
        let shirt = shirtColor ?? nightified(Self.fallbackShirts[(hash & Int.max) % Self.fallbackShirts.count],
                                             sample: sample, attenuation: 0.75)
        let ink = outlineInk(sample)
        let skin = nightified(RGB(r: 252, g: 204, b: 158), sample: sample, attenuation: 0.75)
        let hair = nightified(RGB(r: 41, g: 31, b: 26), sample: sample, attenuation: 0.75)
        var figureContext = context
        if CityRenderPolicies.shouldMirrorBlob(heading: heading) {
            figureContext.concatenate(CGAffineTransform(translationX: point.x, y: 0).scaledBy(x: -1, y: 1).translatedBy(x: -point.x, y: 0))
        }
        let height = (action == .sit ? CityScale.humanSittingHeight : CityScale.humanHeight) * heightScale
        let bodyHeight = height * 0.625
        let headHeight = height - bodyHeight
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: CityScale.humanShoulder, d: 0.24, h: bodyHeight, z0: 0,
            top: shirt, se: shirt.opacity(0.75), sw: shirt.opacity(0.58), ink: ink
        )
        drawOutlinedVoxelBox(
            context: &figureContext, at: point, w: 0.19, d: 0.19, h: headHeight, z0: bodyHeight,
            top: hair, se: skin.opacity(0.86), sw: skin.opacity(0.72), ink: ink
        )
    }

    private static let fallbackShirts: [RGB] = [
        RGB(r: 255, g: 79, b: 161),
        RGB(r: 77, g: 133, b: 242),
        RGB(r: 255, g: 209, b: 64),
        RGB(r: 115, g: 199, b: 89),
        RGB(r: 255, g: 140, b: 51),
    ]

    static func residentActionState(
        plot: CityPlot,
        index: Int,
        date: Date,
        isCelebrating: Bool = false,
        reduceMotion: Bool = false
    ) -> ActorActionState {
        if isCelebrating { return .cheer }
        if plot.mode == .vacant {
            let sitRoll = abs(byteHash("\(plot.id)-vacant-sit-\(index)")) % 2 == 0
            return sitRoll ? .sit : .idle
        }
        guard !reduceMotion else { return .work }
        let period = 14.0
        let seed = Double(abs(byteHash("\(plot.id)-resident-\(index)")) % 97) / 97.0
        let raw = (date.timeIntervalSinceReferenceDate / period) + seed
        let norm = raw - floor(raw)
        if norm < 0.65 { return .work }
        if norm < 0.82 { return .idle }
        return .walk
    }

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

        func shadow(x: CGFloat, y: CGFloat, z: CGFloat, radius: CGFloat) {
            guard let lighting = caster.shadowLighting else { return }
            let height = z - scene.z
            let shift = lighting.displacement(height: height)
            let ground = IsoProjection.project(x + shift.width, y + shift.height, scene.z)
            queue.shadows.add(on: receiver) { ctx in
                Self.airborneShadow(in: &ctx, at: ground, radius: radius, height: height,
                                    lighting: lighting, opacity: opacity)
            }
        }

        switch scene.kind {
        case .picnic:
            let blanket = CityScale.Prop.picnicBlanket
            if voxelFrame != nil {
                prop(id, "prop.picnic.blanket.voxel", anchor, blanket, hit: target, build: CityVoxelProps.picnicBlanket)
                let basket = CityWorldAnchor(x: scene.x, y: scene.y, z: scene.z + blanket.height)
                prop("\(id)-basket", "prop.picnic.basket.voxel", basket, CityScale.Prop.picnicBasket,
                     angle: 1, hit: target, build: CityVoxelProps.picnicBasket)
            } else {
                let point = IsoProjection.project(scene.x, scene.y, scene.z)
                let key = "prop.picnic.blanket"
                let width = spriteAtlas.entry(forKey: key)?.worldWidth ?? 4.4
                let scale = blanket.length * 2 / CGFloat(width)
                let bounds = spriteAtlas.projectedSpriteBounds(key: key, at: point, scaleMultiplier: scale)
                queue.enqueue(.init(id: id, anchor: anchor, sortKey: scene.x + scene.y, screenBounds: bounds,
                                    hitTarget: target, minimumHitRadius: 4)) { ctx in
                    if !spriteAtlas.drawStaticSprite(key: key, context: &ctx, at: point, sample: sample, litFraction: 0,
                                                    opacity: opacity, scaleMultiplier: scale) {
                        let cloth = Self.surfacePath(x: scene.x - blanket.length / 2, y: scene.y - blanket.width / 2,
                                                     w: blanket.length, d: blanket.width, z: scene.z)
                        ctx.fill(cloth, with: .color(nightColor(196, 71, 74, sample: sample).opacity(opacity)))
                    }
                }
            }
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
            let tip = IsoProjection.project(x, y, z)
            let visual = voxelFrame != nil ? box.projectedBounds
                : CGRect(x: tip.x - 2.4, y: tip.y - 3.4, width: 4.8, height: 6.8)
            shadow(x: x, y: y, z: z, radius: 0.2)
            queue.enqueue(.init(id: id, layer: .aerial, anchor: .init(x: x, y: y, z: z), sortKey: box.centroidKey,
                                box: box, screenBounds: visual, hitTarget: target, minimumHitRadius: 4)) { ctx in
                let hand = IsoProjection.project(flyer.x, flyer.y + CityScale.world(4), flyer.z + CityScale.world(11))
                let knot = IsoProjection.project(x, y, z - CityScale.world(1))
                var string = Path()
                CityPixelGrid(pitch: 2 * CityPixelGrid.texel).addLine(&string, from: hand, to: knot)
                ctx.fill(string, with: .color(outlineInk(sample).opacity(0.75 * opacity)))
                if voxelFrame != nil {
                    let index = Int(time * 5 * wind) & 3
                    var canvas = ctx
                    canvas.opacity *= opacity
                    drawVoxel(context: &canvas, key: "prop.kite.voxel.\(index)",
                              at: IsoProjection.project(x, y, bottom), angle: 14, surfaceZ: bottom) {
                        CityVoxelProps.kite(frame: index)
                    }
                } else if !spriteAtlas.drawAnySprite(key: "prop.kite.anim", context: &ctx, at: tip, time: time,
                                                     phaseOffset: seed, speedMultiplier: wind, reduceMotion: reduceMotion,
                                                     sample: sample, litFraction: 0, opacity: opacity) {
                    var kite = Path()
                    kite.addLines([CGPoint(x: tip.x, y: tip.y - 3.4), CGPoint(x: tip.x + 2.4, y: tip.y),
                                   CGPoint(x: tip.x, y: tip.y + 3.4), CGPoint(x: tip.x - 2.4, y: tip.y)])
                    kite.closeSubpath()
                    ctx.fill(kite, with: .color(nightColor(255, 140, 51, sample: sample).opacity(opacity)))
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
            let ballBox = CityWorldBox.around(x: x, y: y, radius: radius, z0: bottom, z1: z + radius)
            let p = IsoProjection.project(x, y, bottom)
            let center = IsoProjection.project(x, y, z)
            shadow(x: x, y: y, z: z, radius: radius)
            queue.enqueue(.init(id: id, anchor: .init(x: x, y: y, z: z), sortKey: ballBox.centroidKey, box: ballBox,
                                hitTarget: target, minimumHitRadius: 4)) { ctx in
                if voxelFrame != nil {
                    var canvas = ctx
                    canvas.opacity *= opacity
                    drawVoxel(context: &canvas, key: "prop.playball", at: p, surfaceZ: bottom, build: CityVoxelProps.playBall)
                } else {
                    let rect = CGRect(x: center.x - 0.8, y: center.y - 0.8, width: 1.6, height: 1.6)
                    ctx.fill(Path(ellipseIn: rect), with: .color(nightColor(255, 209, 64, sample: sample).opacity(opacity)))
                }
            }
        case .gardening:
            let bed = CityWorldAnchor(x: scene.x + Self.gardenBedOffset.x, y: scene.y + Self.gardenBedOffset.y, z: scene.z)
            let size = CityScale.Prop.gardenBed
            if voxelFrame != nil {
                let can = CityWorldAnchor(x: scene.x + Self.wateringCanOffset.x,
                                          y: scene.y + Self.wateringCanOffset.y, z: scene.z)
                prop("\(id)-can", "prop.wateringcan", can, CityScale.Prop.wateringCan, angle: 1, build: CityVoxelProps.wateringCan)
                prop(id, "prop.gardenbed", bed, size, hit: target, build: CityVoxelProps.gardenBed)
            } else {
                let box = CityWorldBox.around(x: bed.x, y: bed.y, radius: size.length / 2, z0: bed.z, z1: bed.z + size.height)
                queue.enqueue(.init(id: id, anchor: bed, sortKey: box.centroidKey, box: box,
                                    hitTarget: target, minimumHitRadius: 4)) { ctx in
                    for index in -1...1 {
                        let point = IsoProjection.project(bed.x + CGFloat(index) * 0.24, bed.y, bed.z + size.height)
                        let sprout = CGRect(x: point.x - 0.4, y: point.y - 0.4, width: 0.8, height: 0.8)
                        ctx.fill(Path(ellipseIn: sprout), with: .color(nightColor(107, 194, 87, sample: sample).opacity(opacity)))
                    }
                }
            }
        }
    }

    private static func airborneShadow(in context: inout GraphicsContext, at ground: CGPoint, radius: CGFloat,
                                       height: CGFloat, lighting: CityLighting.Sample, opacity: Double) {
        let fade = 1 / (1 + max(0, height) * 0.55)
        let r = radius * (0.5 + 0.5 * fade)
        let alpha = lighting.shadowOpacity * opacity * (0.35 + 0.65 * fade)
        guard alpha > 0.005 else { return }
        CityPixelGrid.wash(&context, at: ground, rx: r * IsoProjection.s * 2, ry: r * IsoProjection.fy * 2,
                           color: Self.shadowInk.opacity(alpha))
    }
}

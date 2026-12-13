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

    nonisolated static func dynamicActorCount(fullCount: Int, lod: CityDetailLevel) -> Int {
        guard fullCount > 0 else { return 0 }
        return Int(Double(fullCount) * lod.fade(CityDetailLevel.actors))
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
            let z = (plot.isCivic ? CivicArchetype.slabHeight : CityScale.plotSlabHeight) + 0.02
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
                path.addLines(corners)
                path.closeSubpath()
                let fade = reduceMotion ? 0.6 : (1 - wave)
                context.stroke(path, with: .color(status.pigment.color.opacity(0.85 * fade)), lineWidth: 1.6)
                context.fill(path, with: .color(status.pigment.color.opacity(0.10 * fade)))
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
                for i in 0..<3 {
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
            let height = (plot.isCivic ? CivicArchetype.slabHeight : CityScale.plotSlabHeight) + CGFloat(p) * (3 + 16 * CGFloat(load))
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
        if !frame.carHonks.isEmpty {
            let fill = CityParkingGeometry.civilianFill(allocationFraction: frame.vitals.allocationFraction)
            let placement = staticPaths.placement
            for (index, car) in placement.parkedCars.enumerated() where placement.showsParkedCar(at: index, fill: fill) {
                guard let start = frame.carHonks[Self.parkedCarID(car)],
                      let progress = CityWorldSimulation.eventProgress(since: start, duration: CityWorldSimulation.carHonkDuration, at: date)
                else { continue }
                enqueueHonk(queue: &queue, id: Self.parkedCarID(car), x: car.x, y: car.y, alongX: true,
                            progress: progress, surfaceZ: car.surfaceZ)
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
    /// storm add puddle ripples on asphalt and paved courtyards.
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
        // Ripples are budgeted per screen (24 anchors, phase by index), so
        // anchor them on the viewport rather than the culling margins.
        let visible = plan.viewport.insetBy(dx: -12, dy: -12)
        let anchors = staticPaths.puddleAnchors.filter { visible.contains($0.projected) }
        let ripples = CityWeatherFX.puddleRipples(
            time: time,
            anchors: anchors,
            intensity: mood.tier == .storm ? 1.0 : 0.5
        )
        CityWeatherFX.drawPuddleRipples(ripples, in: &context, sample: sample)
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
                          sample: CityPalette.Sample, band: ZoomBand, date: Date) {
        let data = frame.directives.telemetry
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let lighting = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm)
        let caster = shadowPainter(lighting)
        var dependencies: Set<String> = []
        var reservations: Set<String> = []
        if band != .province {
            for cue in data.queue.values {
                switch cue.kind {
                case .dependency: dependencies.formUnion(cue.targetPlotIDs)
                case .reservation: reservations.formUnion(cue.targetPlotIDs)
                case .blocked: break
                }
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
            let stalled = block?.isStalled == true
            let courier = dependencies.contains(plot.id)
            let reserved = reservations.contains(plot.id)
            guard stalled || freeing || courier || reserved,
                  let site = staticPaths.placement.telemetryFrontages[plot.id] else { continue }
            let seed = Self.byteHash(plot.id)
            let phase = Double(seed & 31) / 8
            let floating = plot.isCivic && civicIslandKey(for: plot) != nil
            let lift = floating ? liveCivicIslandFloatZ(for: plot, time: time) : 0
            let groundCaster = plot.isCivic ? nil : caster
            let layer: CityLiveLayer = floating ? .aerial : .world
            let actorHeading = CityVehicleHeading(direction: site.tangent).angle
            if stalled {
                let shift: CGFloat = courier ? site.workerRun : 0
                let anchor = CityWorldAnchor(x: site.worker.x - site.tangent.dx * shift,
                                            y: site.worker.y - site.tangent.dy * shift, z: site.worker.z)
                enqueueTelemetryActor(queue: &queue, plan: plan, caster: groundCaster, plotID: plot.id, at: anchor,
                                      layer: layer, role: .worker, state: .wait, angle: (actorHeading + 4) & 15, seed: seed,
                                      emote: "emote.question", date: date, sample: sample)
            }
            if courier {
                let moving = !reduceMotion && site.workerRun > 0 && frame.policy.campersOutside && !power.brownout(plot.id)
                let cycle = moving ? CityWorldDirector.positiveRemainder((time + phase) / 3.6, 1) : 0.5
                let progress = CGFloat(1 - abs(2 * cycle - 1))
                let shift = site.workerRun * (stalled ? progress : 2 * progress - 1)
                let anchor = CityWorldAnchor(x: site.worker.x + site.tangent.dx * shift,
                                            y: site.worker.y + site.tangent.dy * shift, z: site.worker.z + lift)
                let state: AgentState = moving ? .walk : .wait
                enqueueTelemetryActor(queue: &queue, plan: plan, caster: groundCaster, plotID: plot.id, at: anchor,
                                      layer: layer, role: .courier, state: state,
                                      angle: (actorHeading + (cycle > 0.5 ? 8 : 0)) & 15,
                                      seed: seed ^ 7, emote: "emote.dependency", date: date, sample: sample)
            }

            guard voxelFrame != nil else { continue }
            if reserved, let site = site.stanchions ?? (freeing ? nil : site.staging) {
                let anchor = CityWorldAnchor(x: site.x, y: site.y, z: site.z + lift)
                enqueueTelemetryProp(queue: &queue, view: plan.visibleRect, id: "\(plot.id)-reserved",
                                     key: "telemetry.reserved", anchor: anchor, radius: 0.43,
                                     height: CityScale.world(22), layer: layer, angle: actorHeading,
                                     caster: groundCaster, receiver: plot.id, build: CityVoxelProps.reservationStanchions)
            }
            if freeing {
                enqueueTelemetryProp(queue: &queue, view: plan.visibleRect, id: "\(plot.id)-dispatch-crates",
                                     key: "telemetry.dispatch-crates", anchor: site.staging, radius: 0.49,
                                     height: CityScale.world(33), caster: caster, receiver: plot.id,
                                     build: CityVoxelProps.dispatchCrates)
                if let pickup = site.pickup {
                    enqueueTelemetryPickup(queue: &queue, plan: plan, caster: caster, plotID: plot.id,
                                           pickup: pickup, time: time + phase, lit: frame.policy.vehicleHeadlightsOn)
                }
            }
        }
        if !data.links.isEmpty {
            enqueueTelemetryLinks(queue: &queue, plan: plan, links: data.links, time: time, night: sample.night)
        }
    }

    private func enqueueTelemetryProp(queue: inout CityLiveQueue, view: CGRect, id: String,
                                      key: String, anchor: CityWorldAnchor, radius: CGFloat, height: CGFloat,
                                      layer: CityLiveLayer = .world,
                                      angle: Int = 0, caster: CityRenderer? = nil, receiver: String? = nil,
                                      box depthBox: CityWorldBox? = nil, opacity: Double = 1,
                                      build: @escaping () -> CityVoxelStack) {
        let box = depthBox ?? .around(x: anchor.x, y: anchor.y, radius: radius,
                                      z0: anchor.z, z1: anchor.z + height)
        let bounds = box.projectedBounds
        guard view.intersects(bounds) else { return }
        let point = IsoProjection.project(anchor.x, anchor.y, anchor.z)
        if let caster {
            queue.shadows.add(on: receiver) { ctx in
                var shadow = ctx
                shadow.opacity *= opacity
                caster.drawVoxel(context: &shadow, key: key, at: point, angle: angle, surfaceZ: anchor.z, build: build)
            }
        }
        queue.enqueue(.init(id: "telemetry-\(id)", layer: layer, anchor: anchor, sortKey: box.centroidKey,
                            box: box, screenBounds: bounds)) { ctx in
            var context = ctx
            context.opacity *= opacity
            drawVoxel(context: &context, key: key, at: point, angle: angle, surfaceZ: anchor.z,
                      nearbyLights: caster != nil, build: build)
        }
    }

    private func enqueueTelemetryActor(queue: inout CityLiveQueue, plan: CityRenderPlan, caster: CityRenderer?,
                                       plotID: String, at anchor: CityWorldAnchor, layer: CityLiveLayer,
                                       role: AgentArchetype, state: AgentState,
                                       angle: Int, seed: Int, emote: String, date: Date, sample: CityPalette.Sample) {
        let point = IsoProjection.project(anchor.x, anchor.y, anchor.z)
        guard plan.visibleRect.insetBy(dx: -8, dy: -9).contains(point) else { return }
        let id = "telemetry-\(plotID)-\(role.rawValue)"
        let depth = blobDepth(x: anchor.x, y: anchor.y, z: anchor.z, foot: point)
        let entity = CitySceneEntity(id: id, layer: layer, anchor: anchor, sortKey: depth.box.centroidKey,
                                     box: depth.box, screenBounds: depth.bounds)
        if let voxelFrame {
            let actor = CityVoxelActors(role: role, state: state, angle: angle, seed: seed, phase: 0,
                                        field: voxelFrame, reduceMotion: reduceMotion)
            if let caster {
                queue.shadows.add(on: plotID) { ctx in
                    caster.drawVoxelActor(actor, context: &ctx, at: point, date: date, sample: sample, surfaceZ: anchor.z)
                }
            }
            queue.enqueue(entity) { ctx in
                drawVoxelActor(actor, context: &ctx, at: point, date: date, sample: sample,
                               surfaceZ: anchor.z, emote: emote)
            }
        } else {
            queue.enqueue(entity) { ctx in
                drawBlob(context: &ctx, at: point, key: id, heading: CGSize(width: 1, height: 0),
                         date: date, sample: sample, surfaceZ: anchor.z, role: .agent,
                         action: state == .walk ? .walk : .wait, emoteKey: emote)
            }
        }
    }

    private func enqueueTelemetryPickup(queue: inout CityLiveQueue, plan: CityRenderPlan, caster: CityRenderer,
                                        plotID: String, pickup: CityTelemetryFrontage.Pickup, time: Double, lit: Bool) {
        let cycle = reduceMotion ? 4 : CityWorldDirector.positiveRemainder(time, 12)
        guard cycle < 10 else { return }
        let arrival = min(1, cycle / 2.5)
        let departure = min(1, max(0, (cycle - 7.5) / 2.5))
        let distance = pickup.approach * CGFloat(arrival * (2 - arrival) - 1 + departure * departure)
        let center = CGPoint(x: pickup.stop.x + distance * pickup.heading.dx,
                             y: pickup.stop.y + distance * pickup.heading.dy)
        let opacity = min(1, cycle * 4, (10 - cycle) * 4)
        let style = CityScale.Vehicle.serviceTruck
        let rect = CityActorFootprints.roadVehicleBounds(center: center, heading: pickup.heading, style: style)
        let box = CityWorldBox(x: rect.minX, y: rect.minY, w: rect.width, d: rect.height, z0: 0, z1: style.height)
        enqueueTelemetryProp(queue: &queue, view: plan.visibleRect, id: "\(plotID)-dispatch-pickup",
                             key: "telemetry.pickup.\(lit)", anchor: CityWorldAnchor(x: center.x, y: center.y, z: 0),
                             radius: 0, height: style.height, angle: CityVehicleHeading(direction: pickup.heading).angle,
                             caster: caster, box: box, opacity: opacity) {
            CityVoxelVehicles.dispatchPickup(lit: lit)
        }
    }

    private func enqueueTelemetryLinks(queue: inout CityLiveQueue, plan: CityRenderPlan,
                                       links: [CityTelemetryDirectives.Link], time: Double, night: Double) {
        // Both ends can be offscreen while the arc crosses the viewport.
        var anchors: [String: CityWorldAnchor] = [:]
        func roof(_ id: String) -> CityWorldAnchor? {
            if let existing = anchors[id] { return existing }
            guard let plot = scape.plots.first(where: { $0.id == id }), ruinTier(for: plot)?.dark != true else { return nil }
            let anchor: CityWorldAnchor
            if plot.isCivic {
                let mass = plot.civicArchetype.silo
                let lift = civicIslandKey(for: plot) == nil ? 0 : liveCivicIslandFloatZ(for: plot, time: time)
                anchor = CityWorldAnchor(x: plot.x + mass.footprint.midX, y: plot.y + mass.footprint.midY,
                                         z: CivicArchetype.slabHeight + mass.roofH + lift)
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
            guard plan.visibleRect.intersects(bounds) else { continue }
            let path = Path { path in
                path.move(to: a)
                path.addQuadCurve(to: b, control: crest)
            }
            let id = "telemetry-link-\(link.jobID)-\(link.sourcePlotID)-\(link.destinationPlotID)"
            queue.enqueue(.init(id: id, layer: .aerial, anchor: from, sortKey: from.x + from.y,
                                screenBounds: bounds)) { ctx in
                let contour = CityFantasyFX.color(0x244068)
                let core = CityFantasyFX.color(0x88CFFA)
                ctx.stroke(path, with: .color(contour.opacity(0.35 + 0.16 * night)), lineWidth: 2.2)
                ctx.stroke(path, with: .color(core.opacity(0.46 + 0.28 * night)), lineWidth: 0.85)
                var packets = Path(), sparks = Path()
                for index in 0..<3 {
                    let t = CGFloat(CityWorldDirector.positiveRemainder(
                        (reduceMotion ? 0.12 : time * 0.48) + seed + Double(index) / 3, 1))
                    let s = 1 - t
                    let p = CGPoint(x: s * s * a.x + 2 * s * t * crest.x + t * t * b.x,
                                    y: s * s * a.y + 2 * s * t * crest.y + t * t * b.y)
                    CityFantasyFX.addTexel(&packets, p, 11)
                    CityFantasyFX.addTexel(&sparks, p, 5)
                }
                CityFantasyFX.fill(&ctx, packets, 0x78C7FA, 0.9)
                CityFantasyFX.fill(&ctx, sparks, 0xF4FAFF, 1)
            }
        }
    }

    private func enqueueStaleVeil(queue: inout CityLiveQueue, plot: CityPlot, time: Double, night: Double) {
        let anchor = CityWorldAnchor(x: plot.x + plot.w * 0.48, y: plot.y + plot.d * 0.65, z: 1.5)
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
                var haze = ctx
                haze.translateBy(x: p.x, y: p.y)
                haze.scaleBy(x: 1, y: height * 0.34 / radius)
                haze.fill(Path(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)),
                          with: .radialGradient(
                            Gradient(colors: [mist.opacity(index == 1 ? 0.30 : 0.21), .clear]),
                            center: .zero, startRadius: 0, endRadius: radius
                          ))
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
            if plot.isCivic {
                guard civicIslandKey(for: plot) != nil else { continue }
                let load = mood.cpuLoadByPlotID[plot.id] ?? 0
                let floatZ = liveCivicIslandFloatZ(for: plot, time: time)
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
            guard cooling || failure?.arc == true || (tier == nil && node.hasOwnJob && voxelFrame == nil) else { continue }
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
                if cooling || failure?.arc == true {
                    drawRoofEvent(&ctx, anchor: roofBase, failure: failure, time: time, wind: mood.wind)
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
            let roof = voxelFrame != nil ? CityVoxelBuildings.roofAnchor(plot: plot, building: tower) : CityWorldAnchor(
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

    /// The walking crowd: one depth item per agent. Sprites resolve through
    /// `firstAvailableKey`; a missing sheet falls back to the voxel blob.
    func enqueueAgents(
        queue: inout CityLiveQueue,
        frames: [CityAgentFrame],
        plan: CityRenderPlan,
        sample: CityPalette.Sample,
        date: Date,
        policy: CityWorldPolicy
    ) {
        let visible = plan.visibleRect.insetBy(dx: -12, dy: -16)
        let lighting = voxelFrame?.lighting ?? CityLighting.sample(palette: sample, storm: storm)
        let caster = shadowPainter(lighting)
        for frame in frames where policy.campersOutside || !frame.seatedCamper {
            let foot = IsoProjection.project(frame.x, frame.y, frame.z)
            guard visible.contains(foot) else { continue }
            let emote = frame.emote == "emote.alarm" ? frame.emote
                : telemetryQueueEmote(jobID: frame.pendingJobID) ?? frame.emote
            let id = receiver(x: frame.x, y: frame.y, z: frame.z, plan: plan)
            let floorZ: CGFloat = id == nil ? 0 : CityWorldDirector.plotSlabHeight
            let lift = max(0, frame.z - floorZ)
            let visualBounds: CGRect?
            let actorHeight: CGFloat
            let draw: CityLiveDraw
            if let voxelFrame {
                let actor = CityVoxelActors(agent: frame, field: voxelFrame, reduceMotion: reduceMotion)
                visualBounds = actor.bounds(at: foot)
                actorHeight = actor.height
                queue.shadows.add(on: id) { ctx in
                    caster.drawVoxelActor(actor, context: &ctx, at: foot, date: date, sample: sample,
                                          surfaceZ: floorZ, lift: lift)
                }
                draw = { [self] ctx in
                    drawVoxelActor(actor, context: &ctx, at: foot, date: date, sample: sample,
                                   surfaceZ: floorZ, lift: lift, emote: emote, phase: frame.animationPhase)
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
                queue.shadows.add(on: id) { ctx in
                    Self.roundShadow(in: &ctx, at: IsoProjection.project(frame.x, frame.y, floorZ),
                                     radius: isCorgi ? CityScale.corgiWidth / 2 : CityScale.humanShoulder / 2,
                                     height: bodyHeight, lighting: lighting, jump: lift + leap)
                }
                draw = { [self] ctx in
                    drawAgent(frame, context: &ctx, foot: foot, at: bodyAnchor, sprite: sprite, key: key, sample: sample,
                              date: date, emote: emote)
                }
            }
            queue.enqueue(
                CitySceneEntity(
                    id: "agent-\(frame.id)",
                    layer: .world,
                    anchor: CityWorldAnchor(x: frame.x, y: frame.y, z: frame.z),
                    sortKey: IsoProjection.sortKey(x: frame.x, y: frame.y),
                    box: .around(x: frame.x, y: frame.y,
                                 radius: frame.archetype == .corgi ? CityScale.corgiLength / 2 : CityScale.humanShoulder / 2,
                                 z0: frame.z, z1: frame.z + actorHeight),
                    screenBounds: visualBounds,
                    projectedVisualBounds: visualBounds,
                    hitTarget: .agent(frame.id),
                    minimumHitRadius: 8
                ),
                draw: draw
            )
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
        case .hurry: 1.7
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
        let accent = frame.archetype == .own
            ? nil
            : Color(hue: frame.accentHue, saturation: 0.55, brightness: 0.86)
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
                litFraction: (frame.state == .work || frame.state == .repair || frame.state == .cheer) ? 1.0 : 0.35,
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
            case .walk, .umbrellaWalk, .hurry: .walk
            case .idle, .chat: .idle
            case .sit: .sit
            case .wait: .wait
            case .work, .repair: .work
            case .cheer: .cheer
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
        lightningTargets: (CGFloat?, CGFloat?)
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

    static func pairedShirts(plotID: String) -> (Color, Color) {
        let (a, b) = pairedShirtIndexes(plotID: plotID)
        return (actorShirtPalette[a], actorShirtPalette[b])
    }

    /// Depth box and screen bounds for a `drawBlob` actor standing at
    /// (x, y, z). Voxel actors are sized for the tallest pose they can strike
    /// (an umbrella walk), so nothing behind them paints over their head.
    func blobDepth(x: CGFloat, y: CGFloat, z: CGFloat, foot: CGPoint) -> (box: CityWorldBox, bounds: CGRect) {
        let voxel = voxelFrame != nil
        let height = voxel ? CityScale.umbrellaHeight + CityScale.world(1) : CityScale.humanHeight
        let half: CGFloat = voxel ? 2.8 : CityScale.humanShoulder * IsoProjection.s
        // Voxel crowns lean back up to one point past their height line.
        let rise = height * IsoProjection.fz + (voxel ? 1 : 0)
        return (.around(x: x, y: y, radius: CityScale.humanShoulder / 2, z0: z, z1: z + height),
                CGRect(x: foot.x - half, y: foot.y - rise, width: 2 * half, height: rise + 1.5))
    }

    func drawBlob(
        context: inout GraphicsContext,
        at point: CGPoint,
        key: String,
        heading: CGSize,
        date: Date,
        sample: CityPalette.Sample,
        surfaceZ: CGFloat = 0,
        lift: CGFloat = 0,
        opacity: Double = 1,
        shirtColor: Color? = nil,
        role: ActorRole = .researcher,
        action: ActorActionState = .idle,
        fpsOverride: Double? = nil,
        speedMultiplier: Double = 1.0,
        emoteKey: String? = nil
    ) {
        guard opacity > 0 else { return }
        let hash = stableByteHash(key)
        if let voxelFrame {
            let archetype: AgentArchetype = switch role {
            case .own: .own
            case .researcher: .researcher
            case .agent: action == .work ? .worker : .courier
            case .shopper: .visitor
            }
            let state: AgentState = switch action {
            case .walk: speedMultiplier >= 1.25 ? .hurry : .walk
            case .idle: .idle
            case .sit: .sit
            case .work: .work
            case .wait: .wait
            case .cheer: .cheer
            }
            let phase = Double((hash & Int.max) % 97) / 17
            let actor = CityVoxelActors(role: archetype, state: state, angle: CityVoxelActors.angle(projected: heading),
                                        seed: hash, phase: phase, field: voxelFrame, reduceMotion: reduceMotion,
                                        speed: speedMultiplier)
            drawVoxelActor(actor, context: &context, at: point, date: date, sample: sample,
                           surfaceZ: surfaceZ, lift: lift, opacity: opacity, emote: emoteKey, phase: phase)
            return
        }
        if let shadowLighting {
            Self.roundShadow(in: &context, at: CGPoint(x: point.x, y: point.y + lift * IsoProjection.fz),
                             radius: CityScale.humanShoulder / 2,
                             height: action == .sit ? CityScale.humanSittingHeight : CityScale.humanHeight,
                             lighting: shadowLighting, jump: lift, opacity: opacity)
            return
        }
        let actorKeys = Self.actorSpriteCandidates(role: role, action: action)
        if let actorKey = spriteAtlas.firstAvailableKey(actorKeys) {
            let shirt = shirtColor ?? Self.actorShirtPalette[(hash & Int.max) % Self.actorShirtPalette.count]
            var spriteContext = context
            spriteContext.opacity *= opacity
            let phaseOffset = Double(abs(hash) % 97) / 17.0
            if spriteAtlas.drawAnySprite(
                key: actorKey,
                context: &spriteContext,
                at: point,
                headingRadians: Double(atan2(heading.height, heading.width)),
                flipX: CityRenderPolicies.shouldMirrorBlob(heading: heading),
                time: date.timeIntervalSinceReferenceDate,
                phaseOffset: phaseOffset,
                fpsOverride: fpsOverride,
                speedMultiplier: speedMultiplier,
                reduceMotion: reduceMotion,
                sample: sample,
                litFraction: (action == .work || action == .cheer) ? 1.0 : 0.35,
                // The operator's own avatar keeps its authored marigold kit.
                accentColor: role == .own ? nil : shirt
            ) {
                if let emoteKey {
                    let bubbleHeight = action == .sit ? CityScale.humanSittingHeight : CityScale.humanHeight
                    drawEmoteBubble(
                        key: emoteKey,
                        context: &context,
                        at: point,
                        aboveWorldHeight: bubbleHeight,
                        date: date,
                        sample: sample,
                        opacity: opacity,
                        phaseSeed: phaseOffset
                    )
                }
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
        figureContext.opacity *= opacity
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

    private static let actorSpriteKeys = [
        "actor.researcher.walk",
        "actor.own.walk",
        "actor.agent.walk",
        "actor.worker.work",
    ]

    static func humanSpriteBounds(at point: CGPoint, spriteAtlas: CitySpriteAtlas = .shared) -> CGRect {
        if spriteAtlas.firstAvailableKey(actorSpriteKeys) != nil {
            return CGRect(x: point.x - 4.2, y: point.y - 10.8, width: 8.4, height: 11.4)
        }
        return CGRect(x: point.x - 1.6, y: point.y - 4.1, width: 3.2, height: 4.7)
    }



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

    /// Leisure vignettes - picnics, kites, dog walks, ball games, gardening -
    /// one deterministic scene per plot apron so districts feel lived-in even
    /// between jobs. Motion derives only from the frame date.
    func drawActivities(
        context: inout GraphicsContext,
        plot: CityPlot,
        scene: CityWorldDirector.ActivityScene,
        date: Date,
        sample: CityPalette.Sample,
        band: ZoomBand,
        lod: CityDetailLevel,
        windAllocation: Double = 0.5,
        corgiJoyful: Bool = false,
        clicked: Bool,
        hoverPoint: CGPoint? = nil,
        camera: CityCamera? = nil,
        leisure: Double = 1
    ) {
        let opacity = Self.dynamicActorOpacity(lod: lod) * leisure
        guard opacity > 0 else { return }
        let time = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        switch scene.kind {
        case .picnic:
            drawPicnic(
                context: &context,
                scene: scene,
                plotID: plot.id,
                date: date,
                sample: sample,
                opacity: opacity,
                windAllocation: windAllocation,
                corgiJoyful: corgiJoyful,
                hoverPoint: hoverPoint,
                camera: camera
            )
        case .kite:
            drawKite(
                context: &context,
                scene: scene,
                plotID: plot.id,
                time: time,
                date: date,
                sample: sample,
                opacity: opacity,
                windAllocation: windAllocation,
                clicked: clicked
            )
        case .dogWalk:
            drawDogWalk(
                context: &context,
                scene: scene,
                plotID: plot.id,
                time: time,
                date: date,
                sample: sample,
                opacity: opacity,
                windAllocation: windAllocation,
                corgiJoyful: corgiJoyful
            )
        case .ballGame:
            drawBallGame(context: &context, scene: scene, plotID: plot.id, time: time, date: date, sample: sample, opacity: opacity, clicked: clicked)
        case .gardening:
            drawGardening(context: &context, scene: scene, plotID: plot.id, date: date, sample: sample, opacity: opacity, clicked: clicked)
        }
    }

    func activityHitBounds(
        scene: CityWorldDirector.ActivityScene, plotID: String, time: TimeInterval, corgiJoyful: Bool, windAllocation: Double
    ) -> CGRect {
        let z = scene.z + 0.05
        let voxel = voxelFrame != nil
        switch scene.kind {
        case .kite:
            let flyer = Self.humanSpriteBounds(at: IsoProjection.project(scene.x, scene.y, z), spriteAtlas: spriteAtlas)
            let tip = kitePose(scene: scene, plotID: plotID, time: time, windAllocation: windAllocation).tip
            let kite = (voxel ? nil : spriteAtlas.projectedSpriteBounds(key: "prop.kite.anim", at: tip))
                ?? CGRect(x: tip.x - 2.4, y: tip.y - 3.4, width: 4.8, height: 6.8)
            return flyer.union(kite)
        case .ballGame:
            let pose = ballGamePose(scene: scene, time: time)
            return Self.humanSpriteBounds(at: pose.west, spriteAtlas: spriteAtlas)
                .union(Self.humanSpriteBounds(at: pose.east, spriteAtlas: spriteAtlas))
                .union(pose.ball)
        case .gardening:
            let gardener = Self.humanSpriteBounds(at: IsoProjection.project(scene.x, scene.y, z), spriteAtlas: spriteAtlas)
            if voxel {
                let bed = CityScale.Prop.gardenBed
                let offset = Self.gardenBedOffset
                return gardener.union(CityWorldBox(
                    x: scene.x + offset.x - bed.length / 2, y: scene.y + offset.y - bed.width / 2,
                    w: bed.length, d: bed.width, z0: scene.z, z1: scene.z + bed.height
                ).projectedBounds)
            }
            let first = IsoProjection.project(scene.x + 1, scene.y + 0.7, scene.z + 0.16)
            let last = IsoProjection.project(scene.x + 2.4, scene.y + 0.7, scene.z + 0.16)
            return gardener.union(CGRect(x: first.x - 0.7, y: first.y - 0.7,
                                         width: last.x - first.x + 1.4, height: last.y - first.y + 1.4))
        case .picnic, .dogWalk:
            break
        }
        if scene.kind == .picnic {
            if voxel {
                let blanket = CityScale.Prop.picnicBlanket
                let seats = Self.picnicSitters.map { CGPoint(x: abs($0.dx), y: abs($0.dy)) }
                let reachX = max(blanket.length / 2, (seats.map(\.x).max() ?? 0) + 0.2)
                let reachY = max(blanket.width / 2, (seats.map(\.y).max() ?? 0) + 0.2)
                let rect = CityWorldBox(x: scene.x - reachX, y: scene.y - reachY, w: 2 * reachX, d: 2 * reachY,
                                        z0: scene.z, z1: scene.z + CityScale.humanSittingHeight).projectedBounds
                let corgi = Self.picnicCorgiOffset
                guard let dog = activityCorgi(plotID: plotID, walking: false, joyful: corgiJoyful) else { return rect }
                return rect.union(dog.bounds(at: IsoProjection.project(scene.x + corgi.x, scene.y + corgi.y, z)))
            }
            let anchor = IsoProjection.project(scene.x, scene.y, scene.z + 0.02)
            guard var rect = spriteAtlas.projectedSpriteBounds(key: "prop.picnic.blanket", at: anchor,
                                                               scaleMultiplier: Self.spritePicnicBlanketScale) else {
                return CityWorldBox(x: scene.x - 0.7, y: scene.y - 0.56, w: 1.4, d: 1.12,
                                    z0: scene.z + 0.02, z1: scene.z + 0.02).projectedBounds
            }
            let leap = vignetteCorgiLeap(joyful: corgiJoyful, time: time)
            let dog = IsoProjection.project(scene.x + Self.picnicCorgiOffset.x, scene.y + Self.picnicCorgiOffset.y, z + leap)
            if let dogRect = spriteAtlas.projectedSpriteBounds(key: "prop.corgi.anim", at: dog, flipX: true) {
                rect = rect.union(dogRect)
            }
            return rect
        }
        let pose = dogWalkPose(scene: scene, plotID: plotID, time: time)
        if let actor = activityCorgi(plotID: plotID, walking: true, joyful: corgiJoyful, heading: pose.heading) {
            return actor.bounds(at: pose.dog)
        }
        let leap = vignetteCorgiLeap(joyful: corgiJoyful, time: time)
        let dog = CGPoint(x: pose.dog.x, y: pose.dog.y - leap * IsoProjection.fz)
        return spriteAtlas.projectedSpriteBounds(key: "prop.corgi.anim", at: dog, flipX: pose.flipX)
            ?? CGRect(x: dog.x - 3.2, y: dog.y - 4.3, width: 6.4, height: 6.3)
    }

    private func vignetteCorgiLeap(joyful: Bool, time: TimeInterval) -> CGFloat {
        joyful && !reduceMotion ? CityScale.world(5) * CGFloat(abs(sin(time * 7.5))) : 0
    }

    private func activityCorgi(plotID: String, walking: Bool, joyful: Bool, heading: Int = 4) -> CityVoxelActors? {
        guard let voxelFrame else { return nil }
        let seed = Self.byteHash(plotID)
        return CityVoxelActors(role: .corgi, state: joyful ? .cheer : walking ? .walk : .sit,
                               angle: heading, seed: seed, phase: Double(seed % 17) * 0.2,
                               field: voxelFrame, reduceMotion: reduceMotion)
    }

    /// Walker orbit half-axes in world units; the corgi trots `dogWalkLead`
    /// radians ahead on a slightly wider loop, so the leash stays taut.
    static let dogWalkOrbit = CGSize(width: 0.9, height: 0.6)
    static let dogWalkLead = 0.75
    static let dogWalkSpread: CGFloat = 1.1
    /// The sprite fallback blanket is shrunk to the voxel blanket's ±0.7
    /// footprint (a ground sprite `w` wide covers a ±w/4 iso diamond).
    static var spritePicnicBlanketScale: CGFloat {
        let width = CitySpriteAtlas.shared.entry(forKey: "prop.picnic.blanket")?.worldWidth ?? 4.4
        return 0.7 * 4 / CGFloat(width)
    }
    /// Seated picnickers face each other across the blanket, 0.62 from its centre.
    static let picnicSitters: [(dx: CGFloat, dy: CGFloat, faceX: CGFloat, label: String)] = [
        (0.44, -0.44, -1, "e"),
        (-0.44, 0.44, 1, "w"),
    ]
    static let picnicCorgiOffset = CGPoint(x: 0.25, y: 0.85)
    static let gardenBedOffset = CGPoint(x: 0.6, y: 0)
    static let wateringCanOffset = CGPoint(x: 0.2, y: 0.35)

    private func dogWalkPose(
        scene: CityWorldDirector.ActivityScene, plotID: String, time: TimeInterval
    ) -> (walker: CGPoint, dog: CGPoint, flipX: Bool, heading: Int, dogWorld: CGPoint) {
        let angle = time * 0.45 + Double(stableByteHash("\(plotID)-dog") % 13)
        let orbit = Self.dogWalkOrbit
        let wx = scene.x + CGFloat(cos(angle)) * orbit.width
        let wy = scene.y + CGFloat(sin(angle)) * orbit.height
        let z = scene.z + 0.05
        let walker = IsoProjection.project(wx, wy, z)
        func dogAt(_ a: Double) -> CGPoint {
            CGPoint(x: scene.x + CGFloat(cos(a)) * orbit.width * Self.dogWalkSpread,
                    y: scene.y + CGFloat(sin(a)) * orbit.height * Self.dogWalkSpread)
        }
        let dogAngle = angle + Self.dogWalkLead
        let dogWorld = dogAt(dogAngle)
        let dog = IsoProjection.project(dogWorld.x, dogWorld.y, z)
        let previous = dogAt(dogAngle - 0.15)
        let previousX = IsoProjection.project(previous.x, previous.y, z).x
        let dx = -Double(orbit.width) * sin(dogAngle)
        let dy = Double(orbit.height) * cos(dogAngle)
        let heading = (Int((atan2(dy, dx) * 4 / .pi).rounded()) * 2) & 15
        return (walker, dog, dog.x < previousX, heading, dogWorld)
    }

    private func drawPicnic(
        context: inout GraphicsContext,
        scene: CityWorldDirector.ActivityScene,
        plotID: String,
        date: Date,
        sample: CityPalette.Sample,
        opacity: Double,
        windAllocation: Double = 0.5,
        corgiJoyful: Bool = false,
        hoverPoint: CGPoint? = nil,
        camera: CityCamera? = nil
    ) {
        if voxelFrame != nil {
            drawVoxelPicnic(context: &context, scene: scene, plotID: plotID, date: date, sample: sample,
                            opacity: opacity, corgiJoyful: corgiJoyful, hoverPoint: hoverPoint, camera: camera)
            return
        }
        if let blanketKey = spriteAtlas.firstAvailableKey(["prop.picnic.blanket"]),
           shadowLighting != nil || spriteAtlas.drawStaticSprite(
               key: blanketKey,
               context: &context,
               at: IsoProjection.project(scene.x, scene.y, scene.z + 0.02),
               sample: sample,
               litFraction: 0.0,
               opacity: opacity,
               scaleMultiplier: Self.spritePicnicBlanketScale
           ) {
            let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
            let sitSeed = abs(Self.byteHash("\(plotID)-picnic-emote"))
            let shirts = Self.pairedShirts(plotID: plotID)
            for (idx, sitter) in Self.picnicSitters.reversed().enumerated() {
                let p = IsoProjection.project(scene.x + sitter.dx, scene.y + sitter.dy, scene.z + 0.05)
                let screenP = camera?.apply(p) ?? p
                let nearPointer = hoverPoint.map { hypot($0.x - screenP.x, $0.y - screenP.y) <= 24.0 } ?? false
                let heading = nearPointer
                    ? CGSize(width: (hoverPoint?.x ?? screenP.x) - screenP.x, height: 0)
                    : CGSize(width: sitter.faceX, height: 0)
                let action: ActorActionState = nearPointer ? .cheer : .sit
                let periodicSlot = !reduceMotion && ((Int(floor(t / 4.5)) + sitSeed + idx) % 6 == 0)
                let emote: String? = nearPointer ? "emote.heart" : (periodicSlot ? (idx == 0 ? "emote.coffee" : "emote.heart") : nil)
                drawBlob(
                    context: &context,
                    at: p,
                    key: "\(plotID)-picnic-\(sitter.label)",
                    heading: heading,
                    date: date,
                    sample: sample,
                    surfaceZ: scene.z, lift: 0.05,
                    opacity: opacity,
                    shirtColor: idx == 0 ? shirts.0 : shirts.1,
                    action: action,
                    emoteKey: emote
                )
            }
            let actor = activityCorgi(plotID: plotID, walking: false, joyful: corgiJoyful)
            let corgiKey = actor == nil ? spriteAtlas.firstAvailableKey(["prop.corgi.anim"]) : nil
            if actor != nil || corgiKey != nil {
                // Voxel jumps are articulated relative to a fixed ground pivot.
                let leap = actor == nil ? vignetteCorgiLeap(joyful: corgiJoyful, time: t) : 0
                let corgiPt = IsoProjection.project(scene.x + Self.picnicCorgiOffset.x, scene.y + Self.picnicCorgiOffset.y, scene.z + 0.05 + leap)
                let corgiScreen = camera?.apply(corgiPt) ?? corgiPt
                let nearCorgi = hoverPoint.map { hypot($0.x - corgiScreen.x, $0.y - corgiScreen.y) <= 24.0 } ?? false
                let excited = corgiJoyful || nearCorgi
                let corgiPhase = Double(sitSeed % 23) * 0.25
                if let actor {
                    drawVoxelActor(actor, context: &context, at: corgiPt, date: date, sample: sample,
                                   surfaceZ: scene.z, lift: 0.05, opacity: opacity)
                } else if let shadowLighting {
                    Self.roundShadow(in: &context, at: IsoProjection.project(scene.x + Self.picnicCorgiOffset.x, scene.y + Self.picnicCorgiOffset.y, scene.z),
                                     radius: CityScale.corgiWidth / 2, height: CityScale.corgiHeight,
                                     lighting: shadowLighting, jump: leap, opacity: opacity)
                } else if let corgiKey {
                    _ = spriteAtlas.drawAnySprite(
                        key: corgiKey,
                        context: &context,
                        at: corgiPt,
                        flipX: true,
                        time: date.timeIntervalSinceReferenceDate,
                        phaseOffset: corgiPhase,
                        speedMultiplier: excited ? 2.0 : 1.0,
                        reduceMotion: reduceMotion,
                        sample: sample,
                        litFraction: 0.0,
                        opacity: opacity
                    )
                }
                guard shadowLighting == nil else { return }
                let periodicHeart = !reduceMotion && ((Int(floor(t / 5.5)) + sitSeed) % 5 == 0)
                if excited || periodicHeart {
                    drawEmoteBubble(
                        key: "emote.heart",
                        context: &context,
                        at: corgiPt,
                        aboveWorldHeight: actor?.height ?? CityScale.corgiHeight,
                        date: date,
                        sample: sample,
                        opacity: opacity,
                        phaseSeed: corgiPhase
                    )
                }
            }
            return
        }
        if shadowLighting == nil {
            let blanket = Self.surfacePath(x: scene.x - 0.7, y: scene.y - 0.56, w: 1.4, d: 1.12, z: scene.z + 0.02)
            context.fill(blanket, with: .color(nightified(RGB(r: 255, g: 158, b: 168), sample: sample, attenuation: 0.8).opacity(0.9 * opacity)))
            context.stroke(blanket, with: .color(outlineInk(sample).opacity(0.7 * opacity)), lineWidth: 0.7)
            let basket = IsoProjection.project(scene.x, scene.y, scene.z + 0.18)
            context.fill(
                Path(ellipseIn: CGRect(x: basket.x - 1.1, y: basket.y - 0.85, width: 2.2, height: 1.7)),
                with: .color(nightified(RGB(r: 184, g: 107, b: 46), sample: sample, attenuation: 0.8).opacity(opacity))
            )
        }
        let shirts = Self.pairedShirts(plotID: plotID)
        for sitter in Self.picnicSitters {
            let p = IsoProjection.project(scene.x + sitter.dx, scene.y + sitter.dy, scene.z + 0.05)
            drawBlob(context: &context, at: p, key: "\(plotID)-picnic-\(sitter.label)", heading: CGSize(width: sitter.faceX, height: 0),
                     date: date, sample: sample, surfaceZ: scene.z, lift: 0.05, opacity: opacity,
                     shirtColor: sitter.label == "e" ? shirts.1 : shirts.0, action: .sit)
        }
    }

    /// Voxel picnic: gingham cloth, a waist-high basket between two seated
    /// friends facing each other, and the corgi lounging just off the hem.
    private func drawVoxelPicnic(
        context: inout GraphicsContext,
        scene: CityWorldDirector.ActivityScene,
        plotID: String,
        date: Date,
        sample: CityPalette.Sample,
        opacity: Double,
        corgiJoyful: Bool,
        hoverPoint: CGPoint?,
        camera: CityCamera?
    ) {
        let surface = scene.z + 0.02
        let clothTop = surface + CityScale.Prop.picnicBlanket.height / 2
        var props = context
        props.opacity *= opacity
        drawVoxel(context: &props, key: "prop.picnic.blanket.voxel",
                  at: IsoProjection.project(scene.x, scene.y, surface), surfaceZ: surface) {
            CityVoxelProps.picnicBlanket()
        }
        let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let sitSeed = abs(Self.byteHash("\(plotID)-picnic-emote"))
        let shirts = Self.pairedShirts(plotID: plotID)
        for (idx, sitter) in Self.picnicSitters.enumerated() {
            let p = IsoProjection.project(scene.x + sitter.dx, scene.y + sitter.dy, scene.z + 0.05)
            let screenP = camera?.apply(p) ?? p
            let nearPointer = hoverPoint.map { hypot($0.x - screenP.x, $0.y - screenP.y) <= 24.0 } ?? false
            let heading = nearPointer
                ? CGSize(width: (hoverPoint?.x ?? screenP.x) - screenP.x, height: 0)
                : CGSize(width: sitter.faceX, height: 0)
            let west = sitter.label == "w"
            let periodicSlot = !reduceMotion && ((Int(floor(t / 4.5)) + sitSeed + (west ? 0 : 1)) % 6 == 0)
            let emote: String? = nearPointer ? "emote.heart" : (periodicSlot ? (west ? "emote.coffee" : "emote.heart") : nil)
            drawBlob(
                context: &context,
                at: p,
                key: "\(plotID)-picnic-\(sitter.label)",
                heading: heading,
                date: date,
                sample: sample,
                surfaceZ: scene.z, lift: 0.05,
                opacity: opacity,
                shirtColor: west ? shirts.0 : shirts.1,
                action: nearPointer ? .cheer : .sit,
                emoteKey: emote
            )
            if idx == 0 {
                // Between the two sitters in depth: behind the near friend, over the far one.
                drawVoxel(context: &props, key: "prop.picnic.basket.voxel",
                          at: IsoProjection.project(scene.x, scene.y, clothTop), angle: 1, surfaceZ: clothTop) {
                    CityVoxelProps.picnicBasket()
                }
            }
        }
        guard let actor = activityCorgi(plotID: plotID, walking: false, joyful: corgiJoyful) else { return }
        let offset = Self.picnicCorgiOffset
        let corgiPt = IsoProjection.project(scene.x + offset.x, scene.y + offset.y, scene.z + 0.05)
        drawVoxelActor(actor, context: &context, at: corgiPt, date: date, sample: sample,
                       surfaceZ: scene.z, lift: 0.05, opacity: opacity)
        guard shadowLighting == nil else { return }
        let corgiScreen = camera?.apply(corgiPt) ?? corgiPt
        let nearCorgi = hoverPoint.map { hypot($0.x - corgiScreen.x, $0.y - corgiScreen.y) <= 24.0 } ?? false
        let periodicHeart = !reduceMotion && ((Int(floor(t / 5.5)) + sitSeed) % 5 == 0)
        if corgiJoyful || nearCorgi || periodicHeart {
            drawEmoteBubble(key: "emote.heart", context: &context, at: corgiPt, aboveWorldHeight: actor.height,
                            date: date, sample: sample, opacity: opacity, phaseSeed: Double(sitSeed % 23) * 0.25)
        }
    }

    /// Soft ground shadow under something airborne (kite, ball): shrinks and
    /// fades with height so the object reads as lifted off the lawn.
    static func airborneShadow(in context: inout GraphicsContext, at ground: CGPoint, radius: CGFloat,
                               height: CGFloat, lighting: CityLighting.Sample, opacity: Double) {
        let fade = 1 / (1 + max(0, height) * 0.55)
        let r = radius * (0.5 + 0.5 * fade)
        let alpha = lighting.shadowOpacity * opacity * (0.35 + 0.65 * fade)
        guard alpha > 0.005 else { return }
        for (grow, weight) in [(1.45, 0.4), (1.0, 0.75)] as [(CGFloat, Double)] {
            let rx = r * grow * IsoProjection.s * 1.414, ry = r * grow * IsoProjection.fy * 1.414
            context.fill(Path(ellipseIn: CGRect(x: ground.x - rx, y: ground.y - ry, width: 2 * rx, height: 2 * ry)),
                         with: .color(Self.shadowInk.opacity(alpha * weight)))
        }
    }

    private func kitePose(
        scene: CityWorldDirector.ActivityScene, plotID: String, time: TimeInterval, windAllocation: Double
    ) -> (tip: CGPoint, seed: Double, windSpeed: Double, world: (x: CGFloat, y: CGFloat, z: CGFloat)) {
        let windSpeed = 0.65 + 1.6 * windAllocation
        let seed = Double(abs(Self.byteHash("\(plotID)-kite")) % 7)
        let sway = CGFloat(sin(time * 0.8 * windSpeed + seed)) * 1.1
        let lift = 4.6 + 0.4 * CGFloat(sin(time * 1.7 * windSpeed + seed))
        let world = (x: scene.x + 1.6 + sway, y: scene.y - 0.6, z: scene.z + lift)
        return (IsoProjection.project(world.x, world.y, world.z), seed, windSpeed, world)
    }

    /// Kite strings leave the flyer's raised hand, not a fixed screen offset.
    private func kiteHand(anchor: CGPoint) -> CGPoint {
        CGPoint(x: anchor.x + 0.6, y: anchor.y - CityScale.humanHeight * 0.58 * IsoProjection.fz)
    }

    private func drawKite(
        context: inout GraphicsContext,
        scene: CityWorldDirector.ActivityScene,
        plotID: String,
        time: TimeInterval,
        date: Date,
        sample: CityPalette.Sample,
        opacity: Double,
        windAllocation: Double,
        clicked: Bool
    ) {
        let anchor = IsoProjection.project(scene.x, scene.y, scene.z + 0.05)
        let (tip, seed, windSpeed, kiteWorld) = kitePose(scene: scene, plotID: plotID, time: time, windAllocation: windAllocation)
        let gust = clicked || (!reduceMotion && sin(time * 0.9 + seed) > 0.75)
        drawBlob(
            context: &context,
            at: anchor,
            key: "\(plotID)-kite-flyer",
            heading: CGSize(width: 1, height: 0),
            date: date,
            sample: sample,
            surfaceZ: scene.z, lift: 0.05,
            opacity: opacity,
            action: gust ? .cheer : .idle
        )
        if voxelFrame != nil {
            if let shadowLighting {
                Self.airborneShadow(in: &context, at: IsoProjection.project(kiteWorld.x, kiteWorld.y, scene.z),
                                    radius: 0.2, height: kiteWorld.z - scene.z, lighting: shadowLighting, opacity: opacity)
                return
            }
            let bridle = IsoProjection.project(kiteWorld.x, kiteWorld.y, kiteWorld.z - CityScale.world(1))
            var string = Path()
            string.move(to: kiteHand(anchor: anchor))
            string.addLine(to: bridle)
            context.stroke(string, with: .color(outlineInk(sample).opacity(0.5 * opacity)), lineWidth: 0.5)
            let frame = reduceMotion ? 0 : Int(time * 5 * windSpeed) & 3
            let baseZ = kiteWorld.z - CityScale.world(CityVoxelProps.kiteTailTexels + CityScale.Prop.kite.heightTexels / 2)
            var kite = context
            kite.opacity *= opacity
            drawVoxel(context: &kite, key: "prop.kite.voxel.\(frame)",
                      at: IsoProjection.project(kiteWorld.x, kiteWorld.y, baseZ), angle: 14, surfaceZ: baseZ) {
                CityVoxelProps.kite(frame: frame)
            }
            return
        }
        guard shadowLighting == nil else { return }
        let kiteKey = spriteAtlas.firstAvailableKey(["prop.kite.anim"])
        var string = Path()
        string.move(to: kiteHand(anchor: anchor))
        string.addLine(to: kiteKey != nil ? CGPoint(x: tip.x - 1.1, y: tip.y - 3.5) : CGPoint(x: tip.x, y: tip.y + 1.8))
        context.stroke(string, with: .color(outlineInk(sample).opacity(0.45 * opacity)), lineWidth: 1.0)
        if let kiteKey,
           spriteAtlas.drawAnySprite(
               key: kiteKey,
               context: &context,
               at: tip,
               time: date.timeIntervalSinceReferenceDate,
               phaseOffset: seed * 0.3,
               speedMultiplier: windSpeed,
               reduceMotion: reduceMotion,
               sample: sample,
               litFraction: 0.0,
               opacity: opacity
           ) {
            return
        }
        var kite = Path()
        kite.move(to: CGPoint(x: tip.x, y: tip.y - 3.4))
        kite.addLine(to: CGPoint(x: tip.x + 2.4, y: tip.y))
        kite.addLine(to: CGPoint(x: tip.x, y: tip.y + 3.4))
        kite.addLine(to: CGPoint(x: tip.x - 2.4, y: tip.y))
        kite.closeSubpath()
        context.fill(kite, with: .color(nightified(RGB(r: 255, g: 140, b: 51), sample: sample, attenuation: 0.8).opacity(opacity)))
        context.stroke(kite, with: .color(outlineInk(sample).opacity(0.8 * opacity)), lineWidth: 0.7)
    }

    private func drawDogWalk(
        context: inout GraphicsContext,
        scene: CityWorldDirector.ActivityScene,
        plotID: String,
        time: TimeInterval,
        date: Date,
        sample: CityPalette.Sample,
        opacity: Double,
        windAllocation: Double = 0.5,
        corgiJoyful: Bool = false
    ) {
        let (walker, ground, flipX, heading, dogWorld) = dogWalkPose(scene: scene, plotID: plotID, time: time)
        let actor = activityCorgi(plotID: plotID, walking: true, joyful: corgiJoyful, heading: heading)
        let leap = actor == nil ? vignetteCorgiLeap(joyful: corgiJoyful, time: time) : 0
        let dog = CGPoint(x: ground.x, y: ground.y - leap * IsoProjection.fz)
        if shadowLighting == nil {
            var leash = Path()
            leash.move(to: CGPoint(x: walker.x, y: walker.y - CityScale.humanHeight * 0.55 * IsoProjection.fz))
            let collar = (actor?.height ?? CityScale.corgiHeight) - CityScale.world(6)
            if actor != nil {
                // The voxel corgi's collar sits behind its head, forward of the pivot.
                let facing = Double(heading) * .pi / 8
                let reach = CityScale.world(5)
                leash.addLine(to: IsoProjection.project(dogWorld.x + CGFloat(cos(facing)) * reach,
                                                        dogWorld.y + CGFloat(sin(facing)) * reach,
                                                        scene.z + 0.05 + collar))
            } else {
                leash.addLine(to: CGPoint(x: dog.x, y: dog.y - collar * IsoProjection.fz))
            }
            context.stroke(leash, with: .color(outlineInk(sample).opacity(0.4 * opacity)), lineWidth: 0.5)
        }
        // Both stand on the same lawn, so screen y orders them: a corgi
        // trotting behind the walker must not paint over their chest.
        let corgiBehind = ground.y < walker.y
        if corgiBehind, let actor {
            drawVoxelActor(actor, context: &context, at: dog, date: date, sample: sample,
                           surfaceZ: scene.z, lift: 0.05, opacity: opacity, emote: corgiJoyful ? "emote.heart" : nil)
        }
        drawBlob(
            context: &context,
            at: walker,
            key: "\(plotID)-dog-walker",
            heading: CGSize(width: dog.x - walker.x, height: dog.y - walker.y),
            date: date,
            sample: sample,
            surfaceZ: scene.z, lift: 0.05,
            opacity: opacity,
            action: .walk,
            speedMultiplier: 0.85 + 0.5 * windAllocation
        )
        if let actor {
            if !corgiBehind {
                drawVoxelActor(actor, context: &context, at: dog, date: date, sample: sample,
                               surfaceZ: scene.z, lift: 0.05, opacity: opacity, emote: corgiJoyful ? "emote.heart" : nil)
            }
            return
        }
        if let shadowLighting {
            Self.roundShadow(in: &context, at: CGPoint(x: ground.x, y: ground.y + 0.05 * IsoProjection.fz),
                             radius: CityScale.corgiWidth / 2, height: CityScale.corgiHeight,
                             lighting: shadowLighting, jump: leap, opacity: opacity)
            return
        }
        if let corgiKey = spriteAtlas.firstAvailableKey(["prop.corgi.anim"]),
           spriteAtlas.drawAnySprite(
               key: corgiKey,
               context: &context,
               at: dog,
               flipX: flipX,
               time: date.timeIntervalSinceReferenceDate,
               phaseOffset: Double(abs(Self.byteHash(plotID)) % 17) * 0.2,
               speedMultiplier: corgiJoyful ? 2.0 : 1.15,
               reduceMotion: reduceMotion,
               sample: sample,
               litFraction: 0.0,
               opacity: opacity
           ) {
            if corgiJoyful {
                drawEmoteBubble(
                    key: "emote.heart",
                    context: &context,
                    at: dog,
                    aboveWorldHeight: CityScale.corgiHeight,
                    date: date,
                    sample: sample,
                    opacity: opacity
                )
            }
            return
        }
        drawOutlinedVoxelBox(
            context: &context,
            at: dog,
            w: CityScale.corgiLength,
            d: CityScale.corgiWidth,
            h: CityScale.corgiHeight,
            z0: 0,
            top: nightified(RGB(r: 184, g: 128, b: 71), sample: sample, attenuation: 0.8).opacity(opacity),
            se: nightified(RGB(r: 153, g: 102, b: 51), sample: sample, attenuation: 0.8).opacity(opacity),
            sw: nightified(RGB(r: 133, g: 87, b: 41), sample: sample, attenuation: 0.8).opacity(opacity),
            ink: outlineInk(sample).opacity(0.8 * opacity),
            outlineWidth: 0.6
        )
    }

    private func ballGamePose(
        scene: CityWorldDirector.ActivityScene, time: TimeInterval
    ) -> (west: CGPoint, east: CGPoint, shuttle: CGFloat, ball: CGRect, ballX: CGFloat, ballZ: CGFloat) {
        let reach = Self.ballGameReach
        let west = IsoProjection.project(scene.x - reach, scene.y, scene.z + 0.05)
        let east = IsoProjection.project(scene.x + reach, scene.y, scene.z + 0.05)
        let cycle = CityWorldDirector.positiveRemainder(time * 0.55, 1)
        let shuttle = reduceMotion ? 0.5 : CGFloat(cycle < 0.5 ? cycle * 2 : (1 - cycle) * 2)
        let ballX = scene.x - reach + 2 * reach * shuttle
        let ballZ = 0.36 + 1.25 * 4 * shuttle * (1 - shuttle)
        let ball = IsoProjection.project(ballX, scene.y, scene.z + ballZ)
        return (west, east, shuttle, CGRect(x: ball.x - 0.9, y: ball.y - 0.9, width: 1.8, height: 1.8), ballX, ballZ)
    }

    /// Ball players stand this far either side of the scene anchor.
    static let ballGameReach: CGFloat = 1.25

    private func drawBallGame(context: inout GraphicsContext, scene: CityWorldDirector.ActivityScene, plotID: String, time: TimeInterval, date: Date, sample: CityPalette.Sample, opacity: Double, clicked: Bool) {
        let (west, east, shuttle, rect, ballX, ballZ) = ballGamePose(scene: scene, time: time)
        let westAction: ActorActionState = (clicked || (!reduceMotion && shuttle < 0.18)) ? .cheer : .idle
        let eastAction: ActorActionState = (clicked || (!reduceMotion && shuttle > 0.82)) ? .cheer : .idle
        let shirts = Self.pairedShirts(plotID: plotID)
        drawBlob(context: &context, at: west, key: "\(plotID)-ball-w", heading: CGSize(width: east.x - west.x, height: east.y - west.y), date: date, sample: sample, surfaceZ: scene.z, lift: 0.05, opacity: opacity, shirtColor: shirts.0, action: westAction)
        drawBlob(context: &context, at: east, key: "\(plotID)-ball-e", heading: CGSize(width: west.x - east.x, height: west.y - east.y), date: date, sample: sample, surfaceZ: scene.z, lift: 0.05, opacity: opacity, shirtColor: shirts.1, action: eastAction)
        if voxelFrame != nil {
            if let shadowLighting {
                Self.airborneShadow(in: &context, at: IsoProjection.project(ballX, scene.y, scene.z),
                                    radius: 0.09, height: ballZ, lighting: shadowLighting, opacity: opacity)
                return
            }
            let radius = CityScale.Prop.playBall.height / 2
            let bottom = scene.z + ballZ - radius
            var ball = context
            ball.opacity *= opacity
            drawVoxel(context: &ball, key: "prop.playball", at: IsoProjection.project(ballX, scene.y, bottom),
                      surfaceZ: bottom) { CityVoxelProps.playBall() }
            return
        }
        guard shadowLighting == nil else { return }
        context.fill(Path(ellipseIn: rect), with: .color(nightified(RGB(r: 255, g: 209, b: 64), sample: sample, attenuation: 0.8).opacity(opacity)))
        context.stroke(Path(ellipseIn: rect), with: .color(outlineInk(sample).opacity(0.8 * opacity)), lineWidth: 0.5)
    }

    private func drawGardening(context: inout GraphicsContext, scene: CityWorldDirector.ActivityScene, plotID: String, date: Date, sample: CityPalette.Sample, opacity: Double, clicked: Bool) {
        let gardener = IsoProjection.project(scene.x, scene.y, scene.z + 0.05)
        let t = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        let seed = abs(Self.byteHash("\(plotID)-garden"))
        let showEmote = !reduceMotion && ((Int(floor(t / 5.0)) + seed) % 5 == 0)
        drawBlob(
            context: &context,
            at: gardener,
            key: "\(plotID)-gardener",
            heading: CGSize(width: 1, height: 0.4),
            date: date,
            sample: sample,
            surfaceZ: scene.z, lift: 0.05,
            opacity: opacity,
            action: clicked ? .cheer : .work,
            speedMultiplier: 0.75,
            emoteKey: clicked || showEmote ? "emote.heart" : nil
        )
        if voxelFrame != nil {
            var props = context
            props.opacity *= opacity
            let can = Self.wateringCanOffset, bed = Self.gardenBedOffset
            drawVoxel(context: &props, key: "prop.wateringcan",
                      at: IsoProjection.project(scene.x + can.x, scene.y + can.y, scene.z), angle: 1,
                      surfaceZ: scene.z) { CityVoxelProps.wateringCan() }
            drawVoxel(context: &props, key: "prop.gardenbed",
                      at: IsoProjection.project(scene.x + bed.x, scene.y + bed.y, scene.z),
                      surfaceZ: scene.z) { CityVoxelProps.gardenBed() }
            return
        }
        guard shadowLighting == nil else { return }
        for index in 0..<3 {
            let sprout = IsoProjection.project(scene.x + 1.0 + CGFloat(index) * 0.7, scene.y + 0.7, scene.z + 0.16)
            let color = index == 1
                ? nightified(RGB(r: 255, g: 158, b: 61), sample: sample, attenuation: 0.8)
                : nightified(RGB(r: 107, g: 194, b: 87), sample: sample, attenuation: 0.8)
            let rect = CGRect(x: sprout.x - 0.7, y: sprout.y - 0.7, width: 1.4, height: 1.4)
            context.fill(Path(ellipseIn: rect), with: .color(color.opacity(opacity)))
            context.stroke(Path(ellipseIn: rect), with: .color(outlineInk(sample).opacity(0.7 * opacity)), lineWidth: 0.5)
        }
    }
}

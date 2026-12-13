import AppKit
import SwiftUI

extension CityRenderer {
    // MARK: - Titan

    nonisolated static func hasTitanSprite(in atlas: CitySpriteAtlas) -> Bool {
        atlas.firstAvailableKey([
            "landmark.titan.awake",
            "landmark.titan.sleeping",
            "landmark.titan",
        ]) != nil
    }

    var hasTitanSprite: Bool {
        Self.hasTitanSprite(in: spriteAtlas)
    }

    static func titanSpriteWorldOffset(
        for golemPose: CityIsometricTitanGeometry,
        scape: CityScape,
        staticPaths: CitySceneStaticPaths,
        spriteAtlas: CitySpriteAtlas = .shared,
        renderStyle: CityRenderStyle = .voxel
    ) -> CGSize {
        let islandPlots = scape.plots.filter {
            $0.isCivic && (renderStyle == .voxel || civicIslandSpriteKey(for: $0, spriteAtlas: spriteAtlas) != nil)
        }
        guard !islandPlots.isEmpty else { return .zero }
        let footprint = golemPose.worldFootprintBounds
        let maxShiftX = max(0, staticPaths.groundWorldBounds.maxX - 3.0 - footprint.maxX)
        let maxShiftY = max(0, staticPaths.groundWorldBounds.maxY - 3.0 - footprint.maxY)
        var neededY: CGFloat = 10.0
        for plot in islandPlots {
            let plotRect = CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d)
            if footprint.maxX + 10.0 > plotRect.minX - 4.0 && footprint.minX < plotRect.maxX + 4.0 {
                neededY = max(neededY, (plotRect.maxY + 10.0) - footprint.minY)
            }
        }
        return CGSize(
            width: min(maxShiftX, 10.0),
            height: min(maxShiftY, max(10.0, neededY))
        )
    }

    func titanSpriteWorldOffset(for golemPose: CityIsometricTitanGeometry) -> CGSize {
        Self.titanSpriteWorldOffset(for: golemPose, scape: scape, staticPaths: staticPaths,
                                   spriteAtlas: spriteAtlas, renderStyle: renderStyle)
    }

    /// Golem runes: glowing eyes and core, and drifting leaves and hearts
    /// on a click-wink.
    func enqueueGolemMoodFX(
        queue: inout CityLiveQueue,
        golemPose: CityIsometricTitanGeometry,
        spriteOffset: CGSize,
        load: Double,
        winkProgress: Double?,
        leafCanopy: CGPoint?,
        sample: CityPalette.Sample
    ) {
        // The stack carries its own surface runes, including their local light.
        let paintedRunes = voxelFrame == nil
        guard paintedRunes || winkProgress != nil else { return }
        let head = golemPose.head.worldBounds.offsetBy(dx: spriteOffset.width, dy: spriteOffset.height)
        let torso = golemPose.torso.worldBounds.offsetBy(dx: spriteOffset.width, dy: spriteOffset.height)
        let eye = golemPose.eyeOpen.worldBounds.offsetBy(dx: spriteOffset.width, dy: spriteOffset.height)
        let headTop = golemPose.head.baseZ + golemPose.head.height + golemPose.head.domePeak
        let torsoTop = golemPose.torso.baseZ + golemPose.torso.height
        let eyeZ = golemPose.eyeOpen.baseZ + golemPose.eyeOpen.height
        let glow = 0.16 + 0.84 * load
        // Runes sit on the head and torso surfaces, so the item hovers just
        // above them; anything standing in front of the golem stays in front.
        queue.add(
            box: CityWorldBox(x: head.minX, y: head.minY, w: head.width, d: head.height, z0: headTop, z1: headTop + 3),
            screenBounds: nil,
            priority: head.maxX + head.maxY + 0.1
        ) { [self] ctx in
            if paintedRunes {
                CityWeatherFX.drawRuneGlow(
                    context: &ctx,
                    at: IsoProjection.project(eye.midX, eye.midY, eyeZ),
                    radius: 5,
                    intensity: winkProgress != nil ? 1 : glow
                )
                CityWeatherFX.drawRuneGlow(
                    context: &ctx,
                    at: IsoProjection.project(torso.midX, torso.midY, torsoTop),
                    radius: 9,
                    intensity: glow * 0.8
                )
            }
            if let winkProgress {
                let shoulder = golemPose.shoulderUp
                let canopy = leafCanopy ?? IsoProjection.project(
                    shoulder.worldBounds.midX + spriteOffset.width,
                    shoulder.worldBounds.midY + spriteOffset.height,
                    shoulder.baseZ + shoulder.height + 3
                )
                drawTitanFallingLeaves(context: &ctx, from: canopy, progress: winkProgress, sample: sample)
                CityWeatherFX.drawHeartBurst(
                    context: &ctx,
                    at: IsoProjection.project(head.midX, head.midY, headTop + 1),
                    progress: winkProgress
                )
            }
        }
    }

    func drawTitanSpriteEye(context: inout GraphicsContext, in bounds: CGRect, awake: Bool,
                           wake: Double, load: Double, gazeTarget: CGPoint?) {
        let openness = CityTitanGaze.eyelidOpenness(wake: wake)
        guard openness > 0 else { return }
        // Right-visible eye coordinates on the sleeping and awake plates.
        let eye = CGPoint(x: bounds.minX + bounds.width * (awake ? 0.433 : 0.414),
                          y: bounds.minY + bounds.height * (awake ? 0.389 : 0.484))
        let gaze = CityTitanGaze.pupilOffset(from: eye, toward: gazeTarget, wake: wake, reduceMotion: reduceMotion)
        let height = (0.4 + 1.3 * openness) * bounds.height / 53
        let width = 2.2 * bounds.width / 78
        let iris = CGRect(x: eye.x + gaze.x - width / 2, y: eye.y + gaze.y - height / 2,
                          width: width, height: height)
        context.fill(Path(iris), with: .color(Color(red: 1, green: 0.75 + 0.2 * load, blue: 0.33)
            .opacity(openness * (0.55 + 0.45 * load))))
    }

    private func drawTitanFallingLeaves(context: inout GraphicsContext, from canopy: CGPoint, progress: Double,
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

    nonisolated static func sleepingTitanGeometry(
        worldBounds: CGRect,
        wake: CGFloat = 0,
        breath: CGFloat = 0
    ) -> CityIsometricTitanGeometry {
        let scale = CityIsometricTitanGeometry.modelScale
        return CityIsometricTitanGeometry(
            x: worldBounds.maxX - 12 - 25 * scale,
            y: worldBounds.maxY - 10 - 25 * scale,
            wake: wake,
            breath: breath
        )
    }

    nonisolated static func titanEyeGlowCenter(
        for geometry: CityIsometricTitanGeometry
    ) -> CGPoint {
        let points = geometry.pupil.facets.flatMap(\.projectedPoints)
        return points.reduce(CGPoint.zero) {
            CGPoint(
                x: $0.x + $1.x / CGFloat(points.count),
                y: $0.y + $1.y / CGFloat(points.count)
            )
        }
    }

    func sleepingTitanGeometry() -> CityIsometricTitanGeometry {
        Self.sleepingTitanGeometry(worldBounds: staticPaths.groundWorldBounds)
    }

    /// Paint role for a golem mass. The anatomy only reads if the shoulder
    /// cap, limbs, hands, and feet carry their own tone; one shared
    /// lavender turns the whole figure into rubble. The golem lies on its
    /// side, so the limb split is ground-side against sky-side rather than
    /// far against near.
    private enum TitanPaint {
        case body
        case cap
        /// Ground-side limb, crushed against the terrain in shadow.
        case limbGround
        /// Sky-side limb, draped on top and catching the light.
        case limbSky
        case extremity
        /// Darker stone socket where two masses meet.
        case joint
    }

    /// Resolves a mass back to its named part. Unknown masses fall back
    /// to the body stone, so a new solid is always painted, never dropped.
    private static func titanPaint(
        for solid: CityTitanSolid,
        in geometry: CityIsometricTitanGeometry
    ) -> TitanPaint {
        switch solid {
        case geometry.torso:
            return .body
        case geometry.shoulderUp:
            return .cap
        case geometry.thighDown, geometry.shinDown,
             geometry.upperArmDown, geometry.forearmDown:
            return .limbGround
        case geometry.thighUp, geometry.shinUp,
             geometry.upperArmUp, geometry.forearmUp:
            return .limbSky
        case geometry.footDown, geometry.footUp, geometry.handDown, geometry.handUp:
            return .extremity
        case geometry.hipCoreDown, geometry.hipCoreUp,
             geometry.kneeCoreDown, geometry.kneeCoreUp,
             geometry.ankleCoreDown, geometry.ankleCoreUp,
             geometry.wristCoreDown, geometry.wristCoreUp,
             geometry.elbowCoreDown, geometry.elbowCoreUp,
             geometry.shoulderCoreUp:
            return .joint
        default:
            return .body
        }
    }

    /// A golem mass is painted independently so ordinary world geometry
    /// can interleave between the reclining body parts. Serves both the
    /// baked static masses and the per-frame posed overlay masses.
    func drawTitanSolid(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        geometry: CityIsometricTitanGeometry,
        solid: CityTitanSolid
    ) {
        let stone = Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ground, 0.18)
        let tint: RGB
        switch Self.titanPaint(for: solid, in: geometry) {
        case .body:
            tint = stone
        case .cap:
            // The sky-side shoulder catches the light above the trunk.
            tint = Self.mixed(stone, CalmCityStyle.paper, 0.10)
        case .limbGround:
            // The ground-side limbs sink into shadow under the body.
            tint = Self.mixed(stone, CalmCityStyle.ink, 0.10)
        case .limbSky:
            tint = Self.mixed(stone, CalmCityStyle.paper, 0.08)
        case .extremity:
            // Hands and feet catch the sky, lifting off the body mass.
            tint = Self.mixed(stone, CalmCityStyle.paper, 0.12)
        case .joint:
            // Joint sockets sink a step below limb stone so the
            // connected articulation reads as carved, not stacked.
            tint = Self.mixed(stone, CalmCityStyle.ink, 0.14)
        }
        fillTitanFacets(context: &context, sample: sample, facets: solid.facets, tint: tint)
    }

    /// Facet shading carries the stone volume. Only the outer crown gets
    /// a quiet crease; outlining every bevel made limbs read as stacked plates.
    private func fillTitanFacets(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        facets: [CityProjectedFacet],
        tint: RGB? = nil
    ) {
        let base = tint ?? Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ground, 0.18)
        for facet in facets {
            let token: RGB
            switch facet.light {
            case .top:
                token = Self.mixed(base, CalmCityStyle.paper, 0.24)
            case .left:
                token = Self.mixed(base, CalmCityStyle.ink, 0.34)
            case .right:
                token = Self.mixed(base, CalmCityStyle.ink, 0.22)
            }
            // Pale stone retains ambient moonlight so the landmark's
            // silhouette and joints remain readable without emissive trim.
            context.fill(facet.path, with: .color(nightified(token, sample: sample, attenuation: 0.68)))
            if facet.light == .top && facet.panel == 0 {
                context.stroke(
                    facet.path,
                    with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.12)),
                    lineWidth: 0.35
                )
            }
        }
    }

    /// The golem's head lives in the live overlay so wakefulness animates
    /// per frame: it lifts off its slumped rest as the cluster fills, the
    /// closed eye slit gives way to an open eye that glows softly at night,
    /// breath keeps a slow bob, and Zzz drifts off the face while it sleeps.
    /// Receives the shared per-pass pose so its geometry, its occluders,
    /// and the posed-mass items all render the same breath phase.
    func drawTitanHead(
        context: inout GraphicsContext,
        sample: CityPalette.Sample,
        date: Date,
        geometry: CityIsometricTitanGeometry,
        wake: Double,
        band: ZoomBand,
        gazeTarget: CGPoint?
    ) {
        let seconds = date.timeIntervalSinceReferenceDate
        // The neck fills the chest-to-head wedge as the head lifts; it
        // belongs to the live pose, so it draws with the head assembly.
        // Face plane tints: the head reads one shade lighter than the
        // body, and the neck sinks darker so head, face, and chest never
        // fuse into one mass.
        let headTint = Self.mixed(CalmCityStyle.lavender, CalmCityStyle.paper, 0.30)
        fillTitanFacets(
            context: &context,
            sample: sample,
            facets: geometry.neck.facets,
            tint: Self.mixed(CalmCityStyle.lavender, CalmCityStyle.ink, 0.30)
        )
        fillTitanFacets(context: &context, sample: sample, facets: geometry.head.facets, tint: headTint)
        fillTitanFacets(context: &context, sample: sample, facets: geometry.brow.facets, tint: headTint)
        // Face features are inlaid stone, not decals: dark solids slightly
        // proud of the face plane, so they hold a crisp edge at every zoom.
        let inlay = Self.mixed(CalmCityStyle.ink, CalmCityStyle.lavender, 0.22)
        fillTitanFacets(context: &context, sample: sample, facets: geometry.mouth.facets, tint: inlay)
        fillTitanFacets(context: &context, sample: sample, facets: geometry.eyeSlit.facets, tint: inlay)
        // Carve the sleep features: the closed eye slit, the mouth seam,
        // and the heavy brow overhang get ink outlines so the face reads as
        // chiseled stone whether the golem drowses or wakes.
        let featureInk = nightified(CalmCityStyle.ink, sample: sample)
        if let slitTop = geometry.eyeSlit.facets.first(where: { $0.light == .top }) {
            context.stroke(slitTop.path, with: .color(featureInk.opacity(0.60)), lineWidth: 0.75)
        }
        if let mouthTop = geometry.mouth.facets.first(where: { $0.light == .top }) {
            context.stroke(mouthTop.path, with: .color(featureInk.opacity(0.50)), lineWidth: 0.65)
        }
        if let browTop = geometry.brow.facets.first(where: { $0.light == .top }) {
            context.stroke(browTop.path, with: .color(featureInk.opacity(0.32)), lineWidth: 0.55)
        }
        if wake > 0 {
            let openness = CityTitanGaze.eyelidOpenness(wake: wake)
            let eyeCenter = Self.titanEyeGlowCenter(for: geometry)
            let gaze = CityTitanGaze.pupilOffset(from: eyeCenter, toward: gazeTarget, wake: wake, reduceMotion: reduceMotion)
            var eyeContext = context
            eyeContext.opacity = openness
            fillTitanFacets(context: &eyeContext, sample: sample, facets: geometry.eyeOpen.facets, tint: inlay)
            // The head lies on its cheek, so the sockets stack along the
            // world up axis: the pupil pair separates vertically and the
            // neck's ground-plane yaw never tilts that separation.
            let eyeOffset = geometry.eyeSocketOffset
            for side in [CGFloat(-1), CGFloat(1)] {
                let offset = CGPoint(x: gaze.x + side * eyeOffset.x, y: gaze.y + side * eyeOffset.y)
                let gazeCenter = CGPoint(x: eyeCenter.x + offset.x, y: eyeCenter.y + offset.y)
                if sample.night > 0.02 {
                    let glowRadius = 2.4 + 5.5 * openness
                    context.fill(
                        Path(ellipseIn: CGRect(
                            x: gazeCenter.x - glowRadius, y: gazeCenter.y - glowRadius,
                            width: glowRadius * 2, height: glowRadius * 2
                        )),
                        with: .radialGradient(
                            Gradient(colors: [
                                Color(red: 1, green: 0.72, blue: 0.35).opacity(0.50 * sample.night * openness),
                                .clear,
                            ]),
                            center: gazeCenter, startRadius: 0, endRadius: glowRadius
                        )
                    )
                }
                var gazeContext = eyeContext
                gazeContext.translateBy(x: offset.x, y: offset.y)
                fillTitanFacets(
                    context: &gazeContext, sample: sample, facets: geometry.pupil.facets,
                    tint: RGB(r: 235, g: 168, b: 82)
                )
            }
        }
        // A stone bridge divides the recessed eye strip into two sockets.
        fillTitanFacets(
            context: &context, sample: sample, facets: geometry.nose.facets,
            tint: headTint
        )
        // Zzz drifts up from the face while the cluster drowses.
        // No band gate: the golem reads as a province landmark, so its sleep
        // charms must survive the fully-zoomed-out view too.
        if wake < 0.3 {
            let footprint = geometry.head.worldFootprint
            let minX = footprint.map(\.x).min() ?? 0
            let maxX = footprint.map(\.x).max() ?? 0
            let minY = footprint.map(\.y).min() ?? 0
            let maxY = footprint.map(\.y).max() ?? 0
            let faceZ = geometry.head.baseZ + geometry.head.height + geometry.head.domePeak
            let drowse = (0.3 - wake) / 0.3
            for index in 0..<3 {
                // Snore glyphs freeze at a fixed drifting trail under
                // Reduce Motion: no idle oscillation, but the settled
                // sleep charm still reads identically at any timestamp.
                let cycle: CGFloat = reduceMotion
                    ? 0.18 + CGFloat(index) * 0.24
                    : CGFloat((seconds / 3.2 + Double(index) / 3)
                        .truncatingRemainder(dividingBy: 1))
                let opacity = (1 - cycle) * 0.78 * drowse
                guard opacity > 0.01 else { continue }
                let point = IsoProjection.project(
                    (minX + maxX) / 2 + CGFloat(cycle) * 1.7,
                    // The face is the head's camera-facing plane, so the
                    // glyphs rise off that side, not the back of the skull.
                    maxY - (maxY - minY) * 0.25,
                    faceZ + CGFloat(cycle) * 5.4
                )
                // World-unit size: scales with the camera like the titan
                // itself instead of shrinking as you zoom in.
                let size = 8 + 3.6 * cycle
                context.draw(
                    Text("z")
                        .font(.system(size: size, weight: .bold, design: .rounded))
                        .foregroundStyle(nightified(CalmCityStyle.ink, sample: sample).opacity(opacity)),
                    at: point,
                    anchor: .center
                )
            }
        }
    }

    // MARK: - Works quarter and civic islands

    func civicIslandFloatZ(for plot: CityPlot) -> CGFloat {
        1.9 - 0.14 * CGFloat(plot.cpuBucket ?? 0)
    }

    func worksChasmBounds() -> CGRect? {
        Self.worksChasmBounds(scape: scape, groundWorldBounds: staticPaths.groundWorldBounds,
                             spriteAtlas: spriteAtlas, renderStyle: renderStyle)
    }

    nonisolated static func worksChasmBounds(
        scape: CityScape, groundWorldBounds: CGRect, spriteAtlas: CitySpriteAtlas, renderStyle: CityRenderStyle = .sprites
    ) -> CGRect? {
        worksChasmBounds(
            plots: scape.plots.filter {
                $0.isCivic && (renderStyle == .voxel || civicIslandSpriteKey(for: $0, spriteAtlas: spriteAtlas) != nil)
            },
            groundWorldBounds: groundWorldBounds, gate: scape.worksGate
        )
    }

    /// Same footprint for terrain placement and painting. Pass the civic
    /// plots that the chasm will enclose, independent of sprite availability.
    nonisolated static func worksChasmBounds(
        plots: [CityPlot], groundWorldBounds: CGRect, gate: CGPoint?
    ) -> CGRect? {
        guard !plots.isEmpty else { return nil }
        let civicBounds = plots.reduce(CGRect.null) { rect, plot in
            rect.union(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d))
        }
        let safeTerrain = groundWorldBounds.insetBy(dx: 3.5, dy: 3.5)
        let gateMinX = gate.map { $0.x + 2.8 } ?? (civicBounds.minX - 4.0)
        let minX = max(safeTerrain.minX, max(gateMinX, civicBounds.minX - 4.5))
        let minY = max(safeTerrain.minY, civicBounds.minY - 2.6)
        let maxX = min(safeTerrain.maxX, civicBounds.maxX + 4.5)
        let maxY = min(safeTerrain.maxY, civicBounds.maxY + 3.0)
        guard maxX > minX, maxY > minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    func isCivicRoadPoint(_ point: (CGFloat, CGFloat), chasm: CGRect?) -> Bool {
        Self.isCivicRoadPoint(point, chasm: chasm, gate: scape.worksGate)
    }

    /// A local street reaching into the civic works zone is never painted,
    /// so nothing (pavement, crowd routes, street furniture) dresses it.
    nonisolated static func isUnpaintedCivicStreet(_ street: [(CGFloat, CGFloat)], chasm: CGRect?, gate: CGPoint?) -> Bool {
        chasm != nil && street.contains { isCivicRoadPoint($0, chasm: chasm, gate: gate) }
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

    func civicIslandSiloOffset(for plot: CityPlot, islandKey: String?) -> (dx: CGFloat, dy: CGFloat) {
        guard renderStyle != .voxel, let islandKey else { return (0, 0) }
        switch islandKey {
        case "island.courtyard", "island.ood":
            return (-7.4, -12.4)
        case "island.debug":
            return (-6.2, -8.5)
        case "island.workshop":
            return (-5.5, -5.8)
        default:
            return (-5.2, -5.2)
        }
    }

    nonisolated static func civicIslandSpriteKey(for plot: CityPlot, spriteAtlas: CitySpriteAtlas) -> String? {
        guard plot.isCivic else { return nil }
        let archetypeKey = "island.\(plot.civicArchetype.rawValue)"
        var candidates: [String] = []
        if plot.isOODCivic { candidates.append("island.ood") }
        if plot.isDebugCivic { candidates.append("island.debug") }
        candidates.append(archetypeKey)
        return spriteAtlas.firstAvailableKey(candidates)
    }

    func civicIslandKey(for plot: CityPlot) -> String? {
        guard plot.isCivic else { return nil }
        if renderStyle == .sprites { return Self.civicIslandSpriteKey(for: plot, spriteAtlas: spriteAtlas) }
        if plot.isOODCivic { return "island.ood" }
        if plot.isDebugCivic { return "island.debug" }
        return "island.\(plot.civicArchetype.rawValue)"
    }

    nonisolated static let annexVents = [CGPoint(x: 4.6, y: 13.2), CGPoint(x: 7.4, y: 13.2)]

    func enqueueCivicMachinery(
        queue: inout CityLiveQueue,
        plot: CityPlot,
        phase: TimeInterval,
        sample: CityPalette.Sample,
        floatZ: CGFloat = 0,
        onFloatingIsland: Bool = false
    ) {
        guard plot.mode == .half || plot.mode == .lit else { return }
        let archetype = plot.civicArchetype
        let islandSortKey: CGFloat? = onFloatingIsland
            ? IsoProjection.sortKey(x: plot.x + plot.w, y: plot.y + plot.d) + 0.01
            : nil
        if let bucket = plot.cpuBucket, bucket > 0 {
            let period: TimeInterval = bucket >= 3 ? 1.8 : 3.2
            let silo = archetype.silo
            let stack = archetype.chimney ?? silo
            let islandKey = onFloatingIsland ? civicIslandKey(for: plot) : nil
            let siloOffset = civicIslandSiloOffset(for: plot, islandKey: islandKey)
            let stackOffsetX: CGFloat = onFloatingIsland ? (archetype.chimney == nil ? siloOffset.dx : civicIslandHallNudge) : 0
            let stackOffsetY: CGFloat = onFloatingIsland ? (archetype.chimney == nil ? siloOffset.dy : civicIslandHallNudge) : 0
            enqueueSmoke(
                queue: &queue,
                id: plot.id,
                x: plot.x + stack.x + stackOffsetX + stack.w / 2,
                y: plot.y + stack.y + stackOffsetY + stack.d / 2,
                z: CivicArchetype.slabHeight + stack.roofH + floatZ,
                period: period,
                phase: phase,
                sample: sample,
                sortKeyOverride: islandSortKey
            )
            if bucket >= 3, archetype == .assembly {
                enqueueSmoke(
                    queue: &queue,
                    id: "\(plot.id)-silo",
                    x: plot.x + silo.x + siloOffset.dx + silo.w / 2,
                    y: plot.y + silo.y + siloOffset.dy + silo.d / 2,
                    z: CivicArchetype.slabHeight + silo.roofH + floatZ,
                    period: period,
                    phase: phase,
                    sample: sample,
                    sortKeyOverride: islandSortKey
                )
            }
        }
        guard archetype == .assembly, plot.mode == .lit else { return }
        let angle = reduceMotion ? 0 : phase * 2 * .pi * 0.6
        let dx = 0.32 * CGFloat(cos(angle)), dy = 0.32 * CGFloat(sin(angle))
        for (i, vent) in Self.annexVents.enumerated() {
            let x = plot.x + vent.x, y = plot.y + vent.y, z = CivicArchetype.slabHeight + 2.5 + floatZ
            let p = IsoProjection.project(x, y, z)
            queue.enqueue(.init(
                id: "fan-\(plot.id)-\(i)",
                layer: .world,
                anchor: .init(x: x, y: y, z: z),
                sortKey: islandSortKey ?? IsoProjection.sortKey(x: x, y: y),
                box: .around(x: x, y: y, radius: 0.35, z0: z, z1: z + 0.2),
                screenBounds: CGRect(x: p.x - 4, y: p.y - 3, width: 8, height: 6)
            )) { ctx in
                stroke(context: &ctx, [IsoProjection.project(x - dx, y - dy, z), IsoProjection.project(x + dx, y + dy, z)],
                       color: outlineInk(sample), width: 0.8)
            }
        }
    }

    func enqueueWorksEntrance(queue: inout CityLiveQueue, gate: CGPoint, pending: [PendingJob], identity: ClusterIdentity,
                                      camera: CityCamera, band: ZoomBand, date: Date, sample: CityPalette.Sample,
                                      lighting: CityLighting.Sample, visibleRect: CGRect) {
        let x = gate.x, y = gate.y
        let p = IsoProjection.project(x, y)
        let bounds = CGRect(x: p.x - 32, y: p.y - 40, width: 75, height: 50)
        guard visibleRect.intersects(bounds) else { return }
        let caster = shadowPainter(lighting)
        queue.shadows.add { ctx in
            for pier in CityPlacementResolver.worksGatePiers(gate: gate) {
                Self.boxShadow(in: &ctx, footprint: pier, height: 2.6, lighting: lighting)
            }
            let shift = lighting.displacement(height: 2.6)
            let lintel = Self.surfacePath(x: x - 1.6 + shift.width, y: y - 0.25 + shift.height, w: 3.2, d: 0.5, z: 0)
            ctx.fill(lintel, with: .color(Self.shadowInk.opacity(lighting.shadowOpacity)))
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
            for pier in CityPlacementResolver.worksGatePiers(gate: gate) {
                civicBox(context: &ctx, x: pier.minX, y: pier.minY, w: pier.width, d: pier.height, bottom: 0, top: 2.6,
                         token: DistrictStyle.Civic.clayBrick, sample: sample, lighting: lighting)
            }
            civicBox(context: &ctx, x: x - 1.6, y: y - 0.25, w: 3.2, d: 0.5, bottom: 2.6, top: 3.0,
                     token: DistrictStyle.Civic.roofSlate, sample: sample, lighting: lighting)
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
        // Waiters stand only on the occupancy-cleared slots resolved once
        // per layout, nearest the gate first, and face the gate.
        let slots = staticPaths.placement.cpuQueueSlots
        let visibleCPUWaiters = min(pending.count, slots.count)
        let queueSpeed = 1.0 + min(1.2, Double(pending.count) * 0.03)
        let tNow = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        for i in 0..<visibleCPUWaiters {
            let job = pending[i]
            let qx = slots[i].x
            let qy = slots[i].y
            let point = IsoProjection.project(qx, qy, 0.05)
            let gatePoint = IsoProjection.project(x, y, 0.05)
            queue.shadows.add { ctx in
                caster.drawBlob(context: &ctx, at: point, key: job.user,
                                heading: CGSize(width: gatePoint.x - point.x, height: gatePoint.y - point.y),
                                date: date, sample: sample, lift: 0.05,
                                role: identity.isOwn(job.user) ? .own : .researcher,
                                action: .wait, speedMultiplier: queueSpeed)
            }
            let showClock = !reduceMotion && ((Int(floor(tNow / 3.0)) + i) % 4 == 0)
            let emote = telemetryQueueEmote(jobID: job.id)
                ?? (showClock ? (identity.isOwn(job.user) ? "emote.spark" : "emote.clock") : nil)
            queue.enqueue(.init(id: "works-queue-\(job.id)", layer: .world, 
                                anchor: .init(x: qx, y: qy, z: 0.05), sortKey: IsoProjection.sortKey(x: qx, y: qy),
                                screenBounds: Self.humanSpriteBounds(at: point, spriteAtlas: spriteAtlas))) { ctx in
                drawBlob(
                    context: &ctx,
                    at: point,
                    key: job.user,
                    heading: CGSize(width: gatePoint.x - point.x, height: gatePoint.y - point.y),
                    date: date,
                    sample: sample,
                    lift: 0.05,
                    shirtColor: carColorRGB(for: job.user).color,
                    role: identity.isOwn(job.user) ? .own : .researcher,
                    action: .wait,
                    speedMultiplier: queueSpeed,
                    emoteKey: emote
                )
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
        sample: CityPalette.Sample,
        hideProjectorBox: Bool
    ) {
        let apex = IsoProjection.project(roof.x, roof.y, roof.z)
        guard CityRenderPolicies.shouldDrawSearchlight(apex: apex, in: visibleRect) else { return }

        let geometry = CityRenderPolicies.searchlightGeometry(apex: apex, angle: angle, cameraScale: cameraScale, target: target)
        let teal = Color(red: 0.31, green: 0.89, blue: 0.76)
        // The hero light of the night: a layered wedge — soft outer edge, hot
        // core, and a near-white spine — bright enough to read at 1x while the
        // capped geometry keeps its bounded screen footprint. Daylight relaxes it.
        let nightBoost = 0.35 + 0.65 * sample.night
        // Beams fade to clear at the tip: a beam that ends mid-air should
        // dissolve, not stop, and neighboring rooftops it crosses stay
        // readable instead of taking a hard teal band.
        var wedge = Path()
        wedge.move(to: apex)
        wedge.addLine(to: geometry.left)
        wedge.addLine(to: geometry.right)
        wedge.closeSubpath()
        context.fill(
            wedge,
            with: .linearGradient(
                Gradient(colors: [teal.opacity(0.16 * nightBoost), teal.opacity(0)]),
                startPoint: apex,
                endPoint: geometry.tip
            )
        )
        let coreLeft = CGPoint(x: geometry.tip.x + (geometry.left.x - geometry.tip.x) * 0.45, y: geometry.tip.y + (geometry.left.y - geometry.tip.y) * 0.45)
        let coreRight = CGPoint(x: geometry.tip.x + (geometry.right.x - geometry.tip.x) * 0.45, y: geometry.tip.y + (geometry.right.y - geometry.tip.y) * 0.45)
        var core = Path()
        core.move(to: apex)
        core.addLine(to: coreLeft)
        core.addLine(to: coreRight)
        core.closeSubpath()
        context.fill(
            core,
            with: .linearGradient(
                Gradient(colors: [Color(red: 0.62, green: 0.97, blue: 0.88).opacity(0.22 * nightBoost), Color(red: 0.62, green: 0.97, blue: 0.88).opacity(0)]),
                startPoint: apex,
                endPoint: geometry.tip
            )
        )
        // Spine as a fading ribbon: strokes cannot gradient, so a narrow
        // triangle standing in for the line lets the hot core dissolve too.
        let spineAngle = atan2(geometry.tip.y - apex.y, geometry.tip.x - apex.x)
        let spineHalf = (0.55 / max(cameraScale, 0.01))
        let perp = CGPoint(x: -sin(spineAngle) * spineHalf, y: cos(spineAngle) * spineHalf)
        var spine = Path()
        spine.move(to: apex)
        spine.addLine(to: CGPoint(x: geometry.tip.x + perp.x, y: geometry.tip.y + perp.y))
        spine.addLine(to: CGPoint(x: geometry.tip.x - perp.x, y: geometry.tip.y - perp.y))
        spine.closeSubpath()
        context.fill(
            spine,
            with: .linearGradient(
                Gradient(colors: [Color(red: 0.91, green: 0.97, blue: 0.96).opacity(0.5 * nightBoost), Color(red: 0.91, green: 0.97, blue: 0.96).opacity(0)]),
                startPoint: apex,
                endPoint: geometry.tip
            )
        )

        if !hideProjectorBox {
            let ink = Color(red: 0.02, green: 0.03, blue: 0.09).opacity(0.9)
            let fixtureScale = 1 / max(cameraScale, 0.01)
            drawOutlinedVoxelBox(
                context: &context,
                at: apex,
                w: 1.12 * fixtureScale,
                d: 0.94 * fixtureScale,
                h: 0.20 * fixtureScale,
                z0: -0.65 * fixtureScale,
                top: Color(red: 0.22, green: 0.68, blue: 0.67),
                se: Color(red: 0.10, green: 0.30, blue: 0.34),
                sw: Color(red: 0.07, green: 0.22, blue: 0.28),
                ink: ink,
                outlineWidth: fixtureScale
            )
            drawOutlinedVoxelBox(
                context: &context,
                at: apex,
                w: 0.62 * fixtureScale,
                d: 0.54 * fixtureScale,
                h: 0.45 * fixtureScale,
                z0: -0.45 * fixtureScale,
                top: Color(red: 0.91, green: 0.97, blue: 0.96),
                se: teal.opacity(0.86),
                sw: Color(red: 0.20, green: 0.61, blue: 0.63),
                ink: ink,
                outlineWidth: fixtureScale
            )
        }

    }

    // MARK: - Kaiju (sprite and procedural fallback)

    /// `landmark.kaiju` manifest geometry: 18 world units tall, frames
    /// 104×101.5 px, anchored at (0.5, 0.94).
    private static let kaijuSpriteWorldHeight: CGFloat = 18
    private static let kaijuSpriteAspect: CGFloat = 104 / 101.5
    /// Painted back plates, head to tail, as frame fractions (facing right).
    private static let kaijuPlateFractions: [CGPoint] = [
        CGPoint(x: 0.62, y: 0.07), CGPoint(x: 0.53, y: 0.05), CGPoint(x: 0.43, y: 0.10),
        CGPoint(x: 0.35, y: 0.22), CGPoint(x: 0.31, y: 0.35), CGPoint(x: 0.27, y: 0.56),
        CGPoint(x: 0.24, y: 0.70), CGPoint(x: 0.13, y: 0.72),
    ]

    /// Telemetry-charged dorsal plates and atomic breath on the non-voxel rig.
    func drawKaijuMoodFX(
        context: inout GraphicsContext,
        pose: CityWorldDirector.KaijuPose,
        time: TimeInterval
    ) {
        let bounds = CityCreatureGeometry.kaijuProjectedBounds(for: pose)
        guard !bounds.isNull, bounds.width > 1 else { return }
        let facing: CGFloat = pose.heading >= 0 ? 1 : -1
        // Dorsal plates run along the back, behind the head. With the
        // landmark sheet, follow its painted plates (fractions of the frame,
        // drawn facing right; mirrored when the sprite flips).
        let ridge: [CGPoint]
        let mouth: CGPoint
        if spriteAtlas.firstAvailableKey(["landmark.kaiju"]) != nil {
            let foot = IsoProjection.project(pose.x, pose.y, pose.bob)
            let height = Self.kaijuSpriteWorldHeight * IsoProjection.fz
            let width = height * Self.kaijuSpriteAspect
            let frame = CGRect(x: foot.x - 0.5 * width, y: foot.y - 0.94 * height, width: width, height: height)
            func place(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
                CGPoint(x: frame.minX + frame.width * (facing > 0 ? u : 1 - u), y: frame.minY + frame.height * v)
            }
            ridge = Self.kaijuPlateFractions.map { place($0.x, $0.y) }
            mouth = place(0.86, 0.20)
        } else {
            ridge = (0..<6).map { index -> CGPoint in
                let u = CGFloat(index) / 5
                let x = facing > 0
                    ? bounds.minX + bounds.width * (0.30 + 0.38 * u)
                    : bounds.maxX - bounds.width * (0.30 + 0.38 * u)
                return CGPoint(x: x, y: bounds.minY + bounds.height * (0.30 - 0.12 * u * (1 - u)))
            }
            mouth = CGPoint(
                x: facing > 0 ? bounds.maxX - bounds.width * 0.08 : bounds.minX + bounds.width * 0.08,
                y: bounds.minY + bounds.height * 0.2
            )
        }
        CityWeatherFX.drawDorsalGlow(
            context: &context,
            points: ridge,
            intensity: max(Double(pose.roar), 0.12 + 0.82 * pose.dorsalCharge),
            time: time
        )
        let strength = max(pose.roar, pose.skyBeam)
        guard strength > 0 else { return }
        let direction = CGVector(dx: facing * IsoProjection.s, dy: -IsoProjection.fz * (pose.skyBeam > 0 ? 2.6 : 0.8))
        let length = pose.skyBeam > 0 ? 240 * pose.skyBeam : 40 + 50 * CGFloat(min(1, (pose.roarProgress ?? 0) * 2))
        CityWeatherFX.drawAtomicBeam(context: &context, mouth: mouth, direction: direction,
                                     length: length, time: time, intensity: Double(strength))
        if !reduceMotion {
            let norm = hypot(direction.dx, direction.dy)
            let tip = CGPoint(x: mouth.x + direction.dx * length / norm, y: mouth.y + direction.dy * length / norm)
            CityKaijuVignetteFX.drawSkySparks(context: &context, from: mouth, to: tip, time: time,
                                             strength: Double(strength))
        }
    }

    /// Bipedal kaiju assembled from tapered world solids: broad haunches over
    /// bent knees, a hip mass leaning forward into a raised ribcage, a pale
    /// belly slung beneath it, short folded arms, a dorsal crest that grows
    /// from the tail tip to the shoulders, and a browed skull with a tapering
    /// muzzle over a dark maw. Parts paint in world-depth order, so the
    /// silhouette reads the same whichever way the creature patrols.
    func drawKaiju(
        context: inout GraphicsContext,
        pose: CityWorldDirector.KaijuPose,
        sample: CityPalette.Sample,
        detail: CityCreatureDetail,
        clay: Bool = false,
        isRoaring: Bool = false,
        date: Date = .distantPast
    ) {
        let attenuation = detail == .silhouette ? 0.52 : 0.58
        let bodyBase = detail == .silhouette
            ? Self.mixed(CalmCityStyle.spruce, CalmCityStyle.ink, 0.54)
            : Self.mixed(CalmCityStyle.spruce, CalmCityStyle.leaf, 0.56)
        func tone(
            _ base: RGB,
            deepen: Double = 0
        ) -> (top: RGB, left: RGB, right: RGB) {
            CityPalette.faceColors(
                base: base,
                sample: sample,
                nightAttenuation: attenuation + deepen
            )
        }
        let clayPalette: (top: RGB, left: RGB, right: RGB) = (
            top: RGB(r: 232, g: 228, b: 222),
            left: RGB(r: 148, g: 142, b: 136),
            right: RGB(r: 192, g: 186, b: 178)
        )
        let bodyFaces = clay ? clayPalette : tone(bodyBase)
        let hideFaces = clay ? clayPalette : tone(Self.mixed(bodyBase, CalmCityStyle.ink, 0.14))
        let tailFaces = clay ? clayPalette : tone(Self.mixed(bodyBase, CalmCityStyle.ink, 0.22))
        let bellyFaces = clay ? clayPalette : tone(Self.mixed(bodyBase, CalmCityStyle.paper, 0.38))
        let scuteFaces = clay ? clayPalette : tone(
            Self.mixed(Self.mixed(bodyBase, CalmCityStyle.paper, 0.60), CalmCityStyle.marigold, 0.14),
            deepen: 0.10
        )
        let headFaces = clay ? clayPalette : tone(Self.mixed(bodyBase, CalmCityStyle.paper, 0.10))
        let jawFaces = clay ? clayPalette : tone(Self.mixed(bodyBase, CalmCityStyle.ink, 0.28), deepen: 0.18)
        let mawFaces = clay ? (top: RGB(r: 120, g: 115, b: 110), left: RGB(r: 96, g: 92, b: 88), right: RGB(r: 110, g: 105, b: 100)) : tone(Self.mixed(CalmCityStyle.ink, CalmCityStyle.coral, 0.22), deepen: 0.10)
        let boneFaces = clay ? clayPalette : tone(Self.mixed(CalmCityStyle.paper, CalmCityStyle.marigold, 0.14), deepen: 0.12)
        let eyeFaces = clay ? clayPalette : tone(CalmCityStyle.paper, deepen: 0.20)
        let pupilFaces = clay ? clayPalette : tone(CalmCityStyle.ink)
        let plateFaces = clay ? (top: RGB(r: 222, g: 218, b: 212), left: RGB(r: 142, g: 136, b: 130), right: RGB(r: 184, g: 178, b: 170)) : CityPalette.faceColors(
            base: Self.mixed(CalmCityStyle.marigold, CalmCityStyle.paper, Double(pose.roar) * 0.3),
            sample: sample,
            nightAttenuation: detail == .silhouette ? 0.38 : 0.48
        )

        if !clay, let kaijuKey = spriteAtlas.firstAvailableKey(["landmark.kaiju"]),
           spriteAtlas.drawAnySprite(
               key: kaijuKey,
               context: &context,
               at: IsoProjection.project(pose.x, pose.y, pose.bob),
               headingRadians: pose.heading >= 0 ? Double.pi / 4 : -3 * Double.pi / 4,
               flipX: pose.heading < 0,
               time: isRoaring ? date.timeIntervalSinceReferenceDate : Double(pose.step),
               speedMultiplier: isRoaring ? 2.4 : 1.0,
               reduceMotion: reduceMotion,
               sample: sample,
               litFraction: isRoaring ? 1.0 : max(0.25, Double(pose.roar))
           ) {
            if isRoaring {
                let headAnchor = IsoProjection.project(pose.x + (pose.heading >= 0 ? 1.4 : -1.4), pose.y - 0.8, 16.5 + pose.bob)
                drawEmoteBubble(
                    key: "emote.spark",
                    context: &context,
                    at: headAnchor,
                    aboveWorldHeight: 2.2,
                    date: date,
                    sample: sample,
                    scaleMultiplier: 1.65
                )
                let burstT = reduceMotion ? 0.45 : date.timeIntervalSinceReferenceDate
                for i in 0..<10 {
                    let angle = Double(i) * (Double.pi * 2 / 10) + burstT * 3.2
                    let dist = CGFloat(6.0 + 10.0 * (0.5 + 0.5 * sin(burstT * 6.5 + Double(i))))
                    let sx = headAnchor.x + CGFloat(cos(angle)) * dist
                    let sy = headAnchor.y - 8 + CGFloat(sin(angle)) * dist * 0.72
                    let sparkColor = i.isMultiple(of: 2)
                        ? Color(red: 1.0, green: 0.82, blue: 0.25)
                        : Color(red: 1.0, green: 0.94, blue: 0.58)
                    context.fill(
                        Path(CGRect(x: sx - 1.2, y: sy - 1.2, width: 2.4, height: 2.4)),
                        with: .color(sparkColor.opacity(0.92))
                    )
                }
            }
            return
        }

        // Mirror the projection about the pivot, equivalent to swapping
        // world X/Y, so the fallback rig occupies the same corridor as voxels.
        let mirror = pose.heading < 0
        let pivot = IsoProjection.project(pose.x, pose.y)
        let reflection = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 2 * pivot.x, ty: 0)
        if mirror { context.concatenate(reflection) }
        defer { if mirror { context.concatenate(reflection) } }
        let heading: CGFloat = 1
        let forward = CGVector(dx: 1, dy: 0)
        let rig = CityActorFootprints.kaiju(
            center: CGPoint(x: pose.x, y: pose.y),
            heading: heading,
            bob: pose.bob,
            step: pose.step,
            tailPhase: pose.tailPhase,
            jawDrop: pose.jawDrop,
            headRear: pose.headRear,
            liveliness: pose.liveliness,
            stride: pose.stride,
            sway: pose.sway
        )

        // Stomp dust: a puff blooms at each foot right after it lands.
        if !clay, detail != .silhouette, pose.stride > 0, pose.state != .stormFlinch {
            for (index, foot) in rig.feet.enumerated() {
                let landPhase: CGFloat = index == 0 ? 0.5 : 0.0
                let rawAge = (pose.step - landPhase).truncatingRemainder(dividingBy: 1)
                let age = rawAge < 0 ? rawAge + 1 : rawAge
                guard age < 0.18 else { continue }
                let t = age / 0.18
                let puffCenter = IsoProjection.project(
                    foot.center.x + heading * 1.4,
                    foot.center.y,
                    0.08
                )
                let radius = 1.2 + t * 3.4
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: puffCenter.x - radius,
                        y: puffCenter.y - radius * 0.55,
                        width: radius * 2,
                        height: radius * 1.1
                    )),
                    with: .color(
                        nightified(CalmCityStyle.paper, sample: sample, attenuation: 0.18)
                            .opacity(Double(1 - t) * 0.35 * Double(pose.liveliness))
                    )
                )
            }
        }

        /// Paints an actor solid as a lofted prism: the rounded lower ring
        /// at `lowerZ` skews into the rounded upper ring at `upperZ`, so a
        /// leaning limb reads as a diagonal slab with a visible knee joint
        /// instead of a vertical column. Solids without an upper ring
        /// extrude straight up. `peak` keeps the beveled crown that stops
        /// parts from ending in flat prisms.
        func sculpt(_ solid: CityActorSolid, peak: CGFloat = 0.22) -> [CityProjectedFacet] {
            func rounded(_ ring: [CGPoint]) -> [CGPoint] {
                var outline: [CGPoint] = []
                outline.reserveCapacity(ring.count * 2)
                for index in ring.indices {
                    let point = ring[index]
                    let previous = ring[(index + ring.count - 1) % ring.count]
                    let next = ring[(index + 1) % ring.count]
                    outline.append(CGPoint(x: point.x * 0.82 + previous.x * 0.18, y: point.y * 0.82 + previous.y * 0.18))
                    outline.append(CGPoint(x: point.x * 0.82 + next.x * 0.18, y: point.y * 0.82 + next.y * 0.18))
                }
                return outline
            }
            func ringCenter(_ ring: [CGPoint]) -> CGPoint {
                let xs = ring.map(\.x)
                let ys = ring.map(\.y)
                return CGPoint(
                    x: ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2,
                    y: ((ys.min() ?? 0) + (ys.max() ?? 0)) / 2
                )
            }
            let base = rounded(solid.vertices)
            guard base.count >= 3 else { return [] }
            let crown: [CGPoint] = {
                guard
                    let upper = solid.upperVertices,
                    upper.count == solid.vertices.count
                else { return base }
                return rounded(upper)
            }()
            let height = max(0, solid.upperZ - solid.lowerZ)
            let z0 = solid.lowerZ
            let z1 = solid.lowerZ + height * (1 - peak)
            let baseCenter = ringCenter(base)
            let crownCenter = ringCenter(crown)
            // Shoulder ring: the crown pulled toward its own centroid, so
            // the sides slope inward under a beveled cap.
            let inset: CGFloat = peak > 0 ? 0.20 : 0
            let shoulder = crown.map { point in
                CGPoint(
                    x: point.x + (crownCenter.x - point.x) * inset,
                    y: point.y + (crownCenter.y - point.y) * inset
                )
            }
            var facets: [CityProjectedFacet] = base.indices.map { index in
                let next = (index + 1) % base.count
                let edgeX = (base[index].x + base[next].x) / 2
                let edgeY = (base[index].y + base[next].y) / 2
                let light: CityFacetLight = edgeX - baseCenter.x >= edgeY - baseCenter.y ? .right : .left
                return CityProjectedFacet(
                    worldPoints: [
                        CityWorldPoint3D(x: base[index].x, y: base[index].y, z: z0),
                        CityWorldPoint3D(x: base[next].x, y: base[next].y, z: z0),
                        CityWorldPoint3D(x: shoulder[next].x, y: shoulder[next].y, z: z1),
                        CityWorldPoint3D(x: shoulder[index].x, y: shoulder[index].y, z: z1),
                    ],
                    panel: index + 1,
                    light: light
                )
            }
            func facetDepth(_ facet: CityProjectedFacet) -> CGFloat {
                facet.worldPoints.reduce(CGFloat(0)) { $0 + $1.x + $1.y }
            }
            facets.sort { facetDepth($0) < facetDepth($1) }
            if peak > 0 {
                let apex = CityWorldPoint3D(
                    x: crownCenter.x, y: crownCenter.y, z: z1 + height * peak
                )
                for index in shoulder.indices {
                    let next = (index + 1) % shoulder.count
                    let edgeX = (shoulder[index].x + shoulder[next].x) / 2
                    let edgeY = (shoulder[index].y + shoulder[next].y) / 2
                    let light: CityFacetLight = edgeX - crownCenter.x >= edgeY - crownCenter.y ? .right : .left
                    facets.append(CityProjectedFacet(
                        worldPoints: [
                            CityWorldPoint3D(x: shoulder[index].x, y: shoulder[index].y, z: z1),
                            CityWorldPoint3D(x: shoulder[next].x, y: shoulder[next].y, z: z1),
                            apex,
                        ],
                        panel: 0,
                        light: light
                    ))
                }
            } else {
                facets.append(CityProjectedFacet(
                    worldPoints: shoulder.map { CityWorldPoint3D(x: $0.x, y: $0.y, z: z1) },
                    panel: 0,
                    light: .top
                ))
            }
            return facets
        }

        func paint(
            _ solid: CityActorSolid,
            _ faces: (top: RGB, left: RGB, right: RGB),
            rimWidth: CGFloat = 0.35,
            peak: CGFloat = 0.22,
            prepared: [CityProjectedFacet]? = nil
        ) {
            let facets = prepared ?? sculpt(solid, peak: peak)
            for facet in facets {
                let side = facet.light == .right ? faces.right : faces.left
                let color = facet.panel == 0 ? Self.mixed(faces.top, side, 0.18) : side
                context.fill(facet.path, with: .color(color.color))
                if facet.panel == 0, rimWidth > 0 {
                    context.stroke(facet.path, with: .color(faces.left.color.opacity(0.16)), lineWidth: rimWidth * 0.5)
                }
            }
        }

        /// Paints a tapered block in world space; `x`/`y` are absolute.
        func paintBlock(
            x: CGFloat,
            y: CGFloat,
            length: CGFloat,
            backWidth: CGFloat,
            frontWidth: CGFloat,
            lowerZ: CGFloat,
            upperZ: CGFloat,
            faces: (top: RGB, left: RGB, right: RGB),
            rimWidth: CGFloat = 0.14,
            peak: CGFloat = 0.22
        ) {
            let vertices = CityActorFootprints.taperedRectangle(
                center: CGPoint(x: x, y: y), heading: forward,
                length: length, backWidth: backWidth, frontWidth: frontWidth
            )
            paint(
                CityActorSolid(center: CGPoint(x: x, y: y), vertices: vertices, lowerZ: lowerZ, upperZ: max(lowerZ, upperZ)),
                faces, rimWidth: rimWidth, peak: peak
            )
        }

        let torsoFacets = sculpt(rig.torso)
        let chestFacets = sculpt(rig.chest)

        // Dorsal crest: blades rooted in the actual spine surface, largest
        // over the hip-to-ribcage transition and tapering toward the neck.
        // Root z derives from whichever back solid owns that station (bob
        // and head lift included), sunk by an embed depth so every blade
        // grows out of the body instead of hovering over the domed back.
        let crest: [(x: CGFloat, y: CGFloat, root: CGFloat, height: CGFloat, length: CGFloat, back: CGFloat, front: CGFloat)] = {
            let spec: [(x: CGFloat, y: CGFloat, height: CGFloat, length: CGFloat, back: CGFloat, front: CGFloat)] = [
                (-2.0, -0.15, 2.5, 1.15, 0.62, 0.30),
                (-0.9, -0.12, 3.0, 1.30, 0.66, 0.32),
                (0.6, -0.10, 2.1, 1.20, 0.60, 0.30),
                (1.9, -0.08, 1.8, 1.00, 0.52, 0.26),
            ]
            // Intersect the actual beveled roof, not a footprint's maximum
            // height: near a tapered edge those are different surfaces.
            let roof = (torsoFacets + chestFacets).filter { $0.panel == 0 }
            func spineTop(at point: CGPoint) -> CGFloat? {
                var top: CGFloat?
                for facet in roof {
                    let a = facet.worldPoints[0], b = facet.worldPoints[1], c = facet.worldPoints[2]
                    let denominator = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
                    guard abs(denominator) > 0.000001 else { continue }
                    let wa = ((b.y - c.y) * (point.x - c.x) + (c.x - b.x) * (point.y - c.y)) / denominator
                    let wb = ((c.y - a.y) * (point.x - c.x) + (a.x - c.x) * (point.y - c.y)) / denominator
                    let wc = 1 - wa - wb
                    guard min(wa, wb, wc) >= -0.000001 else { continue }
                    let z = wa * a.z + wb * b.z + wc * c.z
                    top = max(top ?? z, z)
                }
                return top
            }
            return spec.compactMap { blade in
                let station = CGPoint(x: pose.x + heading * blade.x, y: pose.y + blade.y)
                guard let top = spineTop(at: station) else { return nil }
                return (blade.x, blade.y, top - 0.55, blade.height, blade.length, blade.back, blade.front)
            }
        }()
        // Tail blades ride their segment, so the crest wags with the tail.
        let tailBlades: [(height: CGFloat, length: CGFloat, back: CGFloat, front: CGFloat)] = [
            (1.9, 1.15, 0.62, 0.30),
            (1.5, 1.00, 0.54, 0.26),
            (1.05, 0.86, 0.46, 0.22),
            (0.60, 0.72, 0.38, 0.18),
        ]

        enum Part {
            case tail(Int)
            case crest(Int)
            case foot(Int)
            case leg(Int)
            case joint(Int)
            case arm(Int)
            case torso
            case belly
            case scutes
            case chest
            case neck
            case head
            case muzzle
        }

        let scuteCenter = CGPoint(
            x: rig.belly.center.x,
            y: (rig.belly.vertices.map(\.y).max() ?? rig.belly.center.y) + 0.02
        )
        var parts: [(key: CGFloat, order: Int, part: Part)] = []
        func schedule(_ part: Part, at point: CGPoint) {
            parts.append((
                key: IsoProjection.sortKey(x: point.x, y: point.y),
                order: parts.count,
                part: part
            ))
        }
        for index in rig.tail.indices { schedule(.tail(index), at: rig.tail[index].center) }
        for index in crest.indices {
            schedule(.crest(index), at: CGPoint(
                x: pose.x + heading * crest[index].x,
                y: pose.y + crest[index].y
            ))
        }
        for index in rig.feet.indices { schedule(.foot(index), at: rig.feet[index].center) }
        for index in rig.legs.indices { schedule(.leg(index), at: rig.legs[index].center) }
        for index in rig.arms.indices { schedule(.arm(index), at: rig.arms[index].center) }
        schedule(.torso, at: rig.torso.center)
        for index in rig.joints.indices { schedule(.joint(index), at: rig.joints[index].center) }
        schedule(.belly, at: rig.belly.center)
        schedule(.chest, at: rig.chest.center)
        if detail != .silhouette { schedule(.scutes, at: scuteCenter) }
        schedule(.neck, at: rig.neck.center)
        schedule(.head, at: rig.head.center)
        schedule(.muzzle, at: rig.snout.center)
        parts.sort { $0.key == $1.key ? $0.order < $1.order : $0.key < $1.key }

        for entry in parts {
            switch entry.part {
            case let .tail(index):
                let segment = rig.tail[index]
                paint(segment, tailFaces, rimWidth: 0.25, peak: 0.10)
                guard index < tailBlades.count else { continue }
                let blade = tailBlades[index]
                paintBlock(
                    x: segment.center.x,
                    y: segment.center.y,
                    length: blade.length,
                    backWidth: blade.back,
                    frontWidth: blade.front,
                    lowerZ: segment.upperZ - 0.25,
                    upperZ: segment.upperZ + blade.height,
                    faces: plateFaces, peak: 0.85
                )
            case let .crest(index):
                let blade = crest[index]
                paintBlock(
                    x: pose.x + heading * blade.x,
                    y: pose.y + blade.y,
                    length: blade.length,
                    backWidth: blade.back,
                    frontWidth: blade.front,
                    lowerZ: blade.root,
                    upperZ: blade.root + blade.height,
                    faces: plateFaces,
                    rimWidth: 0.18, peak: 0.85
                )
            case let .foot(index):
                let foot = rig.feet[index]
                paint(foot, hideFaces, peak: 0)
                guard detail != .silhouette else { continue }
                // Three separated toes fan off the front of each planted
                // foot — the middle toe longest — each carrying a bone claw,
                // so the weight-bearing stance reads three-toed, not hooved.
                for toe in [(offset: CGFloat(-0.70), length: CGFloat(1.45)),
                            (offset: CGFloat(0), length: CGFloat(1.7)),
                            (offset: CGFloat(0.70), length: CGFloat(1.45))] {
                    paintBlock(
                        x: foot.center.x + heading * 1.30,
                        y: foot.center.y + toe.offset,
                        length: toe.length,
                        backWidth: 0.66,
                        frontWidth: 0.50,
                        lowerZ: foot.lowerZ,
                        upperZ: foot.lowerZ + 0.92,
                        faces: hideFaces,
                        rimWidth: 0.14, peak: 0.10
                    )
                    paintBlock(
                        x: foot.center.x + heading * (1.30 + toe.length * 0.5 + 0.28),
                        y: foot.center.y + toe.offset,
                        length: 0.62,
                        backWidth: 0.42,
                        frontWidth: 0.16,
                        lowerZ: foot.lowerZ + 0.04,
                        upperZ: foot.lowerZ + 0.50,
                        faces: boneFaces,
                        rimWidth: 0.08
                    )
                }
            case let .leg(index):
                paint(rig.legs[index], hideFaces)
            case let .joint(index):
                // Visible hinge band wrapping the shared joint, flat-topped
                // so it reads as a socket collar rather than another prism.
                paint(rig.joints[index], boneFaces, rimWidth: 0.16, peak: 0)
            case let .arm(index):
                paint(rig.arms[index], hideFaces, rimWidth: 0.28)
            case .torso:
                paint(rig.torso, bodyFaces, rimWidth: 0.45, prepared: torsoFacets)
            case .belly:
                paint(rig.belly, bellyFaces, rimWidth: 0.30)
            case .chest:
                paint(rig.chest, bodyFaces, rimWidth: 0.45, prepared: chestFacets)
            case .scutes:
                // Belly plating: shallow pale bands that hug the underside
                // with hairline gaps, so the belly reads segmented instead
                // of wearing three separate slats.
                for index in 0..<3 {
                    let lower = 8.9 + CGFloat(index) * 1.24
                    paintBlock(
                        x: scuteCenter.x - heading * CGFloat(index) * 0.18,
                        y: scuteCenter.y,
                        length: 3.1 - CGFloat(index) * 0.45,
                        backWidth: 0.22,
                        frontWidth: 0.16,
                        lowerZ: lower,
                        upperZ: lower + 1.08 + pose.bob * 0.5,
                        faces: scuteFaces,
                        rimWidth: 0.10, peak: 0
                    )
                }
            case .neck:
                paint(rig.neck, hideFaces, rimWidth: 0.30)
            case .head:
                paint(rig.head, headFaces, rimWidth: 0.45)
                paint(rig.brow, hideFaces, rimWidth: 0.30)
                // Eyeball and pupil are shallow solids proud of the skull's
                // camera-facing cheek, tucked under the brow overhang.
                let cheekY = (rig.head.vertices.map(\.y).max() ?? rig.head.center.y) - 0.12
                let eyeX = rig.head.center.x + heading * 0.85
                let eyeTop = rig.head.upperZ - 1.20
                paintBlock(
                    x: eyeX,
                    y: cheekY,
                    length: 1.35,
                    backWidth: 0.74,
                    frontWidth: 0.54,
                    lowerZ: eyeTop - 1.05,
                    upperZ: eyeTop,
                    faces: eyeFaces,
                    rimWidth: 0.10
                )
                paintBlock(
                    x: eyeX + heading * 0.24,
                    y: cheekY + 0.24,
                    length: 0.52,
                    backWidth: 0.44,
                    frontWidth: 0.34,
                    lowerZ: eyeTop - 0.80,
                    upperZ: eyeTop - 0.22,
                    faces: pupilFaces,
                    rimWidth: 0
                )
            case .muzzle:
                // The maw is a dark solid between jaw and muzzle: dropping the
                // jaw opens a real mouth instead of widening a painted line.
                paintBlock(
                    x: rig.jaw.center.x,
                    y: rig.jaw.center.y,
                    length: 2.3,
                    backWidth: 1.80,
                    frontWidth: 1.25,
                    lowerZ: rig.jaw.upperZ - 0.20,
                    upperZ: rig.snout.lowerZ + 0.12,
                    faces: mawFaces,
                    rimWidth: 0
                )
                paint(rig.jaw, jawFaces, rimWidth: 0.25)
                paint(rig.snout, headFaces, rimWidth: 0.30)
                guard detail != .silhouette else { continue }
                let lipY = (rig.jaw.vertices.map(\.y).max() ?? rig.jaw.center.y) - 0.06
                for (index, offset) in [CGFloat(-0.62), 0.02, 0.60].enumerated() {
                    let scale = 1 - CGFloat(index) * 0.14
                    paintBlock(
                        x: rig.snout.center.x + heading * offset,
                        y: lipY,
                        length: 0.36 * scale,
                        backWidth: 0.30,
                        frontWidth: 0.18,
                        lowerZ: rig.snout.lowerZ - 0.66 * scale,
                        upperZ: rig.snout.lowerZ + 0.06,
                        faces: boneFaces,
                        rimWidth: 0.08
                    )
                }
                for offset in [CGFloat(-0.35), 0.42] {
                    paintBlock(
                        x: rig.jaw.center.x + heading * offset,
                        y: lipY,
                        length: 0.30,
                        backWidth: 0.26,
                        frontWidth: 0.16,
                        lowerZ: rig.jaw.upperZ - 0.06,
                        upperZ: rig.jaw.upperZ + 0.42,
                        faces: boneFaces,
                        rimWidth: 0.08
                    )
                }
                // Nostril pit near the blunt end of the muzzle.
                let snoutFaceY = (rig.snout.vertices.map(\.y).max() ?? rig.snout.center.y) - 0.05
                paintBlock(
                    x: rig.snout.center.x + heading * 0.92,
                    y: snoutFaceY,
                    length: 0.36,
                    backWidth: 0.30,
                    frontWidth: 0.24,
                    lowerZ: rig.snout.upperZ - 0.80,
                    upperZ: rig.snout.upperZ - 0.40,
                    faces: mawFaces,
                    rimWidth: 0
                )
            }
        }

        // Roar dressing: the tall crest blades glow from the spine up, and a
        // pastel breath cloud puffs out of the muzzle.
        guard !clay, pose.roar > 0.03 else { return }
        for blade in crest where blade.height >= 2.0 {
            let glowCenter = IsoProjection.project(
                pose.x + heading * blade.x,
                pose.y + blade.y,
                blade.root + blade.height
            )
            let glowRadius = 1.8 + pose.roar * 3.2
            context.fill(
                Path(ellipseIn: CGRect(
                    x: glowCenter.x - glowRadius,
                    y: glowCenter.y - glowRadius,
                    width: glowRadius * 2,
                    height: glowRadius * 2
                )),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1, green: 0.72, blue: 0.35).opacity(Double(pose.roar) * (0.38 + 0.2 * sample.night)),
                        .clear,
                    ]),
                    center: glowCenter,
                    startRadius: 0,
                    endRadius: glowRadius
                )
            )
        }
        if detail != .silhouette {
            let breathColor = nightified(
                Self.mixed(CalmCityStyle.coral, CalmCityStyle.paper, 0.45),
                sample: sample,
                attenuation: 0.12
            )
            for index in 0..<3 {
                let drift = 1.2 + CGFloat(index) * 1.3 + pose.roar * 1.4
                let puffCenter = IsoProjection.project(
                    pose.x + heading * (8.0 + drift),
                    rig.snout.center.y,
                    16.9 + pose.bob + pose.headRear
                )
                let radius = (1.6 + CGFloat(index) * 1.1) * (0.6 + 0.7 * pose.roar)
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: puffCenter.x - radius,
                        y: puffCenter.y - radius * 0.8,
                        width: radius * 2,
                        height: radius * 1.6
                    )),
                    with: .color(breathColor.opacity(Double(pose.roar) * (0.42 - Double(index) * 0.11)))
                )
            }
        }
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

    struct HeadlightCone: Equatable {
        let length: CGFloat
        let alpha: Double
    }

    /// Headlight cones exist only at street zoom: province and city cars are a
    /// few pixels wide, and a glowing cone per car would outrank the flagship
    /// searchlight in the night light hierarchy.
    static func headlightCone(band: ZoomBand) -> HeadlightCone? {
        band == .street ? HeadlightCone(length: 1.4, alpha: 0.10) : nil
    }

}

// MARK: - Golem terrace


extension CityRenderer {
    func drawGolemTerrace(context: inout GraphicsContext, caster: CityRenderer, at anchor: CGPoint, visible: CGRect) {
        guard voxelFrame != nil,
              visible.intersects(CGRect(x: anchor.x - 160, y: anchor.y - 98, width: 320, height: 196)) else { return }
        let key = "golem.terrace"
        let scale = CityVoxelGolemTerrace.deckScale
        caster.drawVoxelShadow(context: &context, key: key, at: anchor, scale: scale, build: CityVoxelGolemTerrace.deck)
        drawVoxel(context: &context, key: key, at: anchor, scale: scale, nearbyLights: false,
                  build: CityVoxelGolemTerrace.deck)
    }

    func enqueueGolemTerrace(queue: inout CityLiveQueue, context: inout GraphicsContext, caster: CityRenderer,
                             frame f: CityFantasyFrame.Golem, visible: CGRect, date: Date,
                             pose: CityIsometricTitanGeometry, offset: CGSize, wake: Double, winking: Bool,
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

        if defending {
            for (index, offset) in CityVoxelGolemTerrace.stones.enumerated() {
                let stage = CityVoxelGolemTerrace.stage(stone: index, rise: transition.rise)
                guard stage > 0 else { continue }
                let px = x + offset.x, py = y + offset.y
                let point = IsoProjection.project(px, py, groundZ)
                guard visible.insetBy(dx: -13, dy: -35).contains(point) else { continue }
                let angle = index == 0 || index == 3 ? 15 : index == 2 ? 1 : 0
                let scale = CityVoxelGolemTerrace.runestoneScale
                let height = CityScale.world(CityVoxelGolemTerrace.exposedHeight(stone: index, stage: stage)) * scale
                let key = "golem.stone.\(index).\(stage)"
                let build = { CityVoxelGolemTerrace.runestone(stone: index, stage: stage) }
                caster.drawVoxelShadow(context: &context, key: key, at: point, angle: angle, scale: scale, build: build)
                queue.add(box: .around(x: px, y: py, radius: 1.5, z0: groundZ, z1: groundZ + height),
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
                    let scale = CityVoxelGolemTerrace.shardScale
                    let key = "golem.shard.\(variant)"
                    let build = { CityVoxelGolemTerrace.shard(variant: variant) }
                    let elevation = Int(((z - groundZ) * CityScale.groundTexelsPerWorldUnit / scale / 8).rounded()) * 8
                    caster.drawVoxelShadow(context: &context, key: key, at: IsoProjection.project(px, py, groundZ),
                                           angle: angle, scale: scale, elevation: elevation, build: build)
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
                caster.drawVoxelShadow(context: &context, key: key, at: point, angle: angle, scale: scale, build: build)
                queue.add(box: .around(x: px, y: py, radius: 1.1, z0: groundZ, z1: groundZ + 1.6),
                          screenBounds: nil, priority: IsoProjection.sortKey(x: px, y: py)) { [self] ctx in
                    drawVoxel(context: &ctx, key: key, at: point, angle: angle, surfaceZ: groundZ, scale: scale, build: build)
                }
            }
        }
        let posedBounds = pose.worldFootprintBounds
        let perchWorld = CGPoint(x: posedBounds.midX + offset.width, y: posedBounds.midY + offset.height)
        let perchPivot = IsoProjection.project(perchWorld.x, perchWorld.y)
        guard visible.insetBy(dx: -95, dy: -120).contains(perchPivot) else { return }
        let startle = reduceMotion ? 0 : Self.panicWave(elapsed: panicElapsed, duration: 5)
        let panic = startle > 0 ? Self.wildlifePanic(at: perchWorld, sources: panicSources, radius: 100) : nil
        let flight = startle * (panic?.strength ?? 0)
        let birds = defending && birdsActive && flight > 0 ? 2 : f.birds
        guard birds > 0 || healthy else { return }
        let night = voxelFrame?.sample.night ?? 0
        let extent = pose.nearSortKey + offset.width + offset.height
        queue.enqueue(CitySceneEntity(id: "fantasy-golem-life", layer: .aerial,
                                      anchor: CityWorldAnchor(x: x, y: y, z: 0), sortKey: extent + 0.5)) { [self] ctx in
            if birds > 0 {
                let perches = CityVoxelTitan.shoulderPerches(at: perchPivot, wake: wake, winking: winking)
                for (index, perch) in perches.prefix(birds).enumerated() {
                    if let panic, flight > 0 {
                        let heading = panic.heading + (index == 0 ? -0.36 : 0.36)
                        let distance = flight * (10 + 2 * CGFloat(index))
                        let point = IsoProjection.project(perchWorld.x + cos(heading) * distance,
                                                          perchWorld.y + sin(heading) * distance, flight * 7)
                        let anchor = CGPoint(x: perch.x + point.x - perchPivot.x, y: perch.y + point.y - perchPivot.y)
                        let beat = (Int(time * 11) + index) & 3
                        drawVoxel(context: &ctx, key: "kaiju.wood-bird.\(beat)", at: anchor,
                                  angle: CityVoxelStack.angleStep(heading: heading), scale: 2.1, nearbyLights: false) {
                            CityKaijuVignetteFX.bird(beat: beat)
                        }
                    } else {
                        let peck = !reduceMotion && (Int(time * 1.3 + Double(index) * 1.7) % 5 == 0) ? 1 : 0
                        drawVoxel(context: &ctx, key: CityVoxelFantasy.birdKey(beat: peck), at: perch,
                                  angle: index == 0 ? 3 : 13, scale: 2.1, nearbyLights: false) {
                            CityVoxelFantasy.bird(beat: peck)
                        }
                    }
                }
            }
            guard healthy, transition.bloom > 0 else { return }
            var pollen = Path(), fireflies = Path()
            let cycle = CGFloat((time * 0.24).truncatingRemainder(dividingBy: 1))
            for (index, bed) in CityVoxelGolemTerrace.beds.enumerated() {
                let u = (cycle + CGFloat(index) * 0.617).truncatingRemainder(dividingBy: 1)
                guard u > 0.10, u < 0.90 else { continue }
                let phase = u * 2 * .pi + CGFloat(index)
                let point = IsoProjection.project(x + bed.x + sin(phase) * 0.8, y + bed.y + u * 0.9,
                                                  groundZ + 1.1 + u * 2.5)
                if night > 0.45 && (index % 2 == 0 || sin(phase) > 0) {
                    CityFantasyFX.addTexel(&fireflies, point, 10)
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
            if age < 0.82 {
                CityKaijuVignetteFX.drawDust(context: &context, foot: print, age: age / 0.82)
            }
        }
    }

    func enqueueForestFlock(queue: inout CityLiveQueue, directives: CityWorldDirectives,
                            history: CityCreaturePresentation, now: TimeInterval, visible: CGRect) {
        guard !reduceMotion, voxelFrame != nil, let seconds = directives.panicElapsed,
              (0..<2.6).contains(seconds), let source = directives.panicSources.first else { return }
        let trees = history.flushingTrees(near: source, startedAt: now - seconds, woods: staticPaths.forest)
        let bounds = visible.insetBy(dx: -8, dy: -8)
        for (treeIndex, tree) in trees.enumerated() {
            let dx = tree.x - source.x, dy = tree.y - source.y
            let heading = atan2(dy, dx)
            let canopy = CityScale.world(tree.standardHeightTexels) * 0.89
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
                              surfaceZ: z, scale: 2.4, nearbyLights: false) { CityKaijuVignetteFX.bird(beat: beat) }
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
            CityFantasyFX.addTexel(&body, point, size)
            CityFantasyFX.addTexel(&fringe, CGPoint(x: x - 0.8, y: y - 0.9), size * 0.65)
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

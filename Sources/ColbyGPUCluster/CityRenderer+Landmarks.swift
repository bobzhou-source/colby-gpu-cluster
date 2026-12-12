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
        spriteAtlas: CitySpriteAtlas = .shared
    ) -> CGSize {
        let islandPlots = scape.plots.filter { civicIslandSpriteKey(for: $0, spriteAtlas: spriteAtlas) != nil }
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
        Self.titanSpriteWorldOffset(for: golemPose, scape: scape, staticPaths: staticPaths, spriteAtlas: spriteAtlas)
    }

    /// Golem runes: glowing eyes and core, orbiting pebbles, and on a
    /// click-wink a ground ripple with hearts.
    func enqueueGolemMoodFX(
        queue: inout CityLiveQueue,
        golemPose: CityIsometricTitanGeometry,
        spriteOffset: CGSize,
        wake: Double,
        load: Double,
        winkProgress: Double?,
        time: TimeInterval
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
        let glow = 0.35 + 0.65 * max(wake, load)
        // Runes sit on the head and torso surfaces, so the item hovers just
        // above them; anything standing in front of the golem stays in front.
        queue.add(
            box: CityWorldBox(x: head.minX, y: head.minY, w: head.width, d: head.height, z0: headTop, z1: headTop + 3),
            screenBounds: nil,
            priority: head.maxX + head.maxY + 0.1
        ) { [reduceMotion] ctx in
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
            CityWeatherFX.drawRunePebbles(
                context: &ctx,
                center: IsoProjection.project(head.midX, head.midY, headTop + 0.8),
                radius: 14,
                time: reduceMotion ? 0.6 : time,
                count: 4 + Int((load * 6).rounded()),
                intensity: glow
            )
            if let winkProgress {
                CityWeatherFX.drawStatusRingPulse(
                    context: &ctx,
                    at: IsoProjection.project(torso.midX, torso.maxY + 1, 0.1),
                    progress: winkProgress,
                    color: .emerald
                )
                CityWeatherFX.drawHeartBurst(
                    context: &ctx,
                    at: IsoProjection.project(head.midX, head.midY, headTop + 1),
                    progress: winkProgress
                )
            }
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

    /// Contact patches belong below every world-depth primitive; otherwise a
    /// nearer tree or structure can be darkened by a later titan mass.
    /// Only masses that actually rest on the ground in every pose bake a
    /// patch here — elevated joint cores would otherwise leave a shadow
    /// floating under thin air, and the posed masses paint their own
    /// patches live so nothing stale is left behind when they move.
    func drawTitanContacts(
        context: inout GraphicsContext,
        geometry: CityIsometricTitanGeometry
    ) {
        for solid in geometry.groundedSolids where solid.baseZ <= 0.001 {
            drawTitanContactPatch(context: &context, solid: solid, opacity: 0.08)
        }
    }

    /// One ground patch under a golem mass, at the mass's current posed
    /// footprint so a moving mass never leaves its shadow behind.
    func drawTitanContactPatch(
        context: inout GraphicsContext,
        solid: CityTitanSolid,
        opacity: Double
    ) {
        let points = solid.worldFootprint.map {
            CityWorldPoint3D(x: $0.x, y: $0.y, z: 0.02)
        }
        var contact = Path()
        if let first = points.first?.projected {
            contact.move(to: first)
            for point in points.dropFirst() {
                contact.addLine(to: point.projected)
            }
            contact.closeSubpath()
        }
        context.fill(contact, with: .color(Color.black.opacity(opacity)))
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
        band: ZoomBand
    ) {
        let seconds = date.timeIntervalSinceReferenceDate
        // Ground patch first: as the head lifts off its slumped rest, its
        // shadow stays behind and deepens, which is what makes the
        // elevation read.
        let headContact = geometry.head.worldFootprint.map {
            CityWorldPoint3D(x: $0.x, y: $0.y, z: 0.02)
        }
        var headShadow = Path()
        if let first = headContact.first?.projected {
            headShadow.move(to: first)
            for point in headContact.dropFirst() {
                headShadow.addLine(to: point.projected)
            }
            headShadow.closeSubpath()
        }
        context.fill(headShadow, with: .color(Color.black.opacity(0.05 + 0.07 * wake)))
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
        if wake > 0.1 {
            let openness = min(1, (wake - 0.1) / 0.35)
            let gaze = CityTitanGaze.pupilOffset(
                seconds: seconds,
                wake: wake,
                reduceMotion: reduceMotion
            )
            let eyeCenter = Self.titanEyeGlowCenter(for: geometry)
            fillTitanFacets(context: &context, sample: sample, facets: geometry.eyeOpen.facets, tint: inlay)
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
                var gazeContext = context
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
        Self.worksChasmBounds(scape: scape, staticPaths: staticPaths, spriteAtlas: spriteAtlas)
    }

    nonisolated static func worksChasmBounds(
        scape: CityScape, staticPaths: CitySceneStaticPaths, spriteAtlas: CitySpriteAtlas
    ) -> CGRect? {
        let floatingCivic = scape.plots.filter { civicIslandSpriteKey(for: $0, spriteAtlas: spriteAtlas) != nil }
        guard !floatingCivic.isEmpty else { return nil }
        let civicBounds = floatingCivic.reduce(CGRect.null) { rect, plot in
            rect.union(CGRect(x: plot.x, y: plot.y, width: plot.w, height: plot.d))
        }
        let safeTerrain = staticPaths.groundWorldBounds.insetBy(dx: 3.5, dy: 3.5)
        let gateMinX = scape.worksGate.map { $0.x + 2.8 } ?? (civicBounds.minX - 4.0)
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
        guard let islandKey else { return (0, 0) }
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
        let isOOD = plot.node.partitions.contains { $0.localizedCaseInsensitiveContains("ood") }
            || plot.node.name.localizedCaseInsensitiveContains("ood")
        let isDebug = plot.node.partitions.contains { $0.localizedCaseInsensitiveContains("debug") }
            || plot.node.name.localizedCaseInsensitiveContains("debug")
        let archetypeKey = "island.\(plot.civicArchetype.rawValue)"
        var candidates: [String] = []
        if isOOD { candidates.append("island.ood") }
        if isDebug { candidates.append("island.debug") }
        candidates.append(archetypeKey)
        return spriteAtlas.firstAvailableKey(candidates)
    }

    func civicIslandSpriteKey(for plot: CityPlot) -> String? {
        Self.civicIslandSpriteKey(for: plot, spriteAtlas: spriteAtlas)
    }

    private func drawWorksSkyChasm(
        context: inout GraphicsContext,
        chasm: CGRect,
        sample: CityPalette.Sample,
        band: ZoomBand
    ) {
        let nw = IsoProjection.project(chasm.minX, chasm.minY, 0)
        let ne = IsoProjection.project(chasm.maxX, chasm.minY, 0)
        let se = IsoProjection.project(chasm.maxX, chasm.maxY, 0)
        let sw = IsoProjection.project(chasm.minX, chasm.maxY, 0)
        var chasmPath = Path()
        chasmPath.addLines([nw, ne, se, sw])
        chasmPath.closeSubpath()

        // 1. Recessed sky-chasm basin (lighter than island rock undersides at night)
        let dayChasmTop = Self.mixed(sample.skyTop, CalmCityStyle.water, 0.22)
        let dayChasmBottom = Self.mixed(sample.skyHorizon, CalmCityStyle.skyTop, 0.52)
        let nightChasmTop = RGB(r: 44, g: 60, b: 106)
        let nightChasmBottom = RGB(r: 62, g: 82, b: 134)
        let chasmTop = Self.mixed(dayChasmTop, nightChasmTop, sample.night).color
        let chasmBottom = Self.mixed(dayChasmBottom, nightChasmBottom, sample.night).color
        context.fill(
            chasmPath,
            with: .linearGradient(
                Gradient(colors: [chasmTop, chasmBottom]),
                startPoint: nw,
                endPoint: se
            )
        )

        // 2. Interior stepped cut-limestone cliff rim & bedrock walls (north & west faces)
        var chasmClip = context
        chasmClip.clip(to: chasmPath)
        let fz = IsoProjection.fz
        let corniceH = 0.65 * fz
        let ashlarH = 2.1 * fz
        let cliffBottom = 5.4 * fz

        func wallQuad(_ a: CGPoint, _ b: CGPoint, _ top: CGFloat, _ bottom: CGFloat) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: a.x, y: a.y + top))
            p.addLine(to: CGPoint(x: b.x, y: b.y + top))
            p.addLine(to: CGPoint(x: b.x, y: b.y + bottom))
            p.addLine(to: CGPoint(x: a.x, y: a.y + bottom))
            p.closeSubpath()
            return p
        }

        for (faceIdx, (a, b, shade)) in [(nw, ne, 0.0), (nw, sw, 0.16)].enumerated() {
            let cornice = Self.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.ink, shade * 0.7)
            let ashlar = Self.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.soilDeep, 0.25 + shade)
            let rockUpper = Self.mixed(RGB(r: 86, g: 92, b: 112), CalmCityStyle.ink, shade)
            let rockLower = Self.mixed(RGB(r: 62, g: 68, b: 88), CalmCityStyle.ink, shade)

            chasmClip.fill(wallQuad(a, b, ashlarH, cliffBottom * 0.72), with: .color(nightified(rockUpper, sample: sample)))
            chasmClip.fill(wallQuad(a, b, cliffBottom * 0.72, cliffBottom), with: .color(nightified(rockLower, sample: sample)))
            chasmClip.fill(wallQuad(a, b, corniceH, ashlarH), with: .color(nightified(ashlar, sample: sample)))
            chasmClip.fill(wallQuad(a, b, 0, corniceH), with: .color(nightified(cornice, sample: sample)))

            let blocks = 18
            for idx in 0..<blocks {
                let bh = UInt(bitPattern: Self.byteHash("chasm-wall-\(faceIdx)-\(idx)"))
                let t0 = CGFloat(idx) / CGFloat(blocks)
                let t1 = CGFloat(idx + 1) / CGFloat(blocks)
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                if bh % 3 == 0 {
                    chasmClip.fill(
                        wallQuad(p0, p1, ashlarH, cliffBottom - CGFloat(bh % 4) * 2.5),
                        with: .color(nightified(Self.mixed(rockUpper, CalmCityStyle.ink, 0.22), sample: sample))
                    )
                }
                if bh % 4 == 1 {
                    chasmClip.fill(
                        wallQuad(p0, p1, corniceH, corniceH + 2.4),
                        with: .color(nightified(CalmCityStyle.leafDeep, sample: sample))
                    )
                }
            }
            stroke(
                context: &chasmClip,
                [CGPoint(x: a.x, y: a.y + corniceH), CGPoint(x: b.x, y: b.y + corniceH)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.35),
                width: 0.7
            )
            stroke(
                context: &chasmClip,
                [CGPoint(x: a.x, y: a.y + ashlarH), CGPoint(x: b.x, y: b.y + ashlarH)],
                color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.45),
                width: 0.8
            )
        }
        stroke(
            context: &chasmClip,
            [nw, CGPoint(x: nw.x, y: nw.y + cliffBottom)],
            color: nightified(CalmCityStyle.ink, sample: sample).opacity(0.55),
            width: 1.2
        )

        // 3. Layered stepped-pixel chasm mist / cloud-sea banks underneath the Sky Islands
        let mistKeys = ["chasm.mist.0", "chasm.mist.1"].filter { spriteAtlas.hasSprite(key: $0) }
        if !mistKeys.isEmpty {
            let cols = 4
            let rows = 3
            for r in 0..<rows {
                for c in 0..<cols {
                    let mh = UInt(bitPattern: Self.byteHash("chasm-mist-\(r)-\(c)"))
                    let mx = chasm.minX + chasm.width * (CGFloat(c) + 0.5 + (CGFloat(mh % 41) / 41 - 0.5) * 0.35) / CGFloat(cols)
                    let my = chasm.minY + chasm.height * (CGFloat(r) + 0.55 + (CGFloat((mh >> 6) % 41) / 41 - 0.5) * 0.30) / CGFloat(rows)
                    let key = mistKeys[Int(mh % UInt(mistKeys.count))]
                    _ = spriteAtlas.drawStaticSprite(
                        key: key,
                        context: &chasmClip,
                        at: IsoProjection.project(mx, my, -0.6),
                        sample: sample,
                        litFraction: 0.15,
                        opacity: 0.74 - 0.32 * sample.night,
                        scaleMultiplier: 1.05 + CGFloat((mh >> 12) % 5) * 0.10,
                        flipX: (mh >> 16) % 2 == 1
                    )
                }
            }
        } else {
            // Soft layered pixel cloud-sea fallback underneath the Sky Islands
            let cloudShadow = Self.mixed(sample.skyTop, CalmCityStyle.lavender, 0.45)
            let cloudBody = Self.mixed(CalmCityStyle.paper, sample.skyHorizon, 0.45)
            let cloudHighlight = Self.mixed(CalmCityStyle.paper, sample.skyHorizon, 0.15)
            let nightFade = 1.0 - 0.48 * sample.night

            let veilColor = Self.mixed(dayChasmBottom, cloudBody, 0.50)
            chasmClip.fill(
                chasmPath,
                with: .linearGradient(
                    Gradient(colors: [
                        veilColor.color.opacity(0.06),
                        nightified(veilColor, sample: sample, attenuation: 0.45).opacity(0.38 * nightFade),
                    ]),
                    startPoint: nw,
                    endPoint: se
                )
            )

            let bankRows = 3
            let bankCols = 3
            let px: CGFloat = 2.0
            func snap(_ v: CGFloat) -> CGFloat { (v / px).rounded() * px }
            for r in 0..<bankRows {
                for c in 0..<bankCols {
                    let bh = UInt(bitPattern: Self.byteHash("chasm-cloud-bank-\(r)-\(c)"))
                    let wx = chasm.minX + chasm.width * (CGFloat(c) + 0.5 + (CGFloat(bh % 47) / 47 - 0.5) * 0.46) / CGFloat(bankCols)
                    let wy = chasm.minY + chasm.height * (0.28 + 0.64 * (CGFloat(r) + 0.4 + (CGFloat((bh >> 7) % 43) / 43 - 0.5) * 0.36) / CGFloat(bankRows))
                    let origin = IsoProjection.project(wx, wy, -0.5)
                    let puffCount = 3 + Int((bh >> 11) % 3)
                    var shadowPath = Path()
                    var bodyPath = Path()
                    var hiPath = Path()
                    for p in 0..<puffCount {
                        let ph = UInt(bitPattern: Self.byteHash("chasm-puff-\(r)-\(c)-\(p)"))
                        let lobeDX = snap((CGFloat(ph % 41) / 41 - 0.5) * 64.0)
                        let lobeDY = snap((CGFloat((ph >> 6) % 29) / 29 - 0.5) * 14.0)
                        let rx = snap(18.0 + CGFloat((ph >> 12) % 5) * 5.0)
                        let ry = snap(5.0 + CGFloat((ph >> 15) % 3) * 2.0)
                        var yOff: CGFloat = -ry
                        while yOff <= ry {
                            let norm = max(-1.0, min(1.0, yOff / ry))
                            let halfW = snap(rx * sqrt(max(0.0, 1.0 - norm * norm)))
                            if halfW >= px {
                                let rowX = snap(origin.x + lobeDX) - halfW
                                let rowY = snap(origin.y + lobeDY + yOff)
                                let rowW = halfW * 2
                                bodyPath.addRect(CGRect(x: rowX, y: rowY, width: rowW, height: px))
                                if yOff >= ry * 0.25 {
                                    shadowPath.addRect(CGRect(x: rowX + px, y: rowY + px, width: rowW, height: px))
                                } else if yOff <= -ry * 0.45 {
                                    hiPath.addRect(CGRect(x: rowX + px, y: rowY, width: max(px, rowW - px * 2), height: px))
                                }
                            }
                            yOff += px
                        }
                    }
                    chasmClip.fill(shadowPath, with: .color(nightified(cloudShadow, sample: sample, attenuation: 0.48).opacity(0.32 * nightFade)))
                    chasmClip.fill(bodyPath, with: .color(nightified(cloudBody, sample: sample, attenuation: 0.42).opacity(0.42 * nightFade)))
                    chasmClip.fill(hiPath, with: .color(nightified(cloudHighlight, sample: sample, attenuation: 0.36).opacity(0.36 * nightFade)))
                }
            }
        }

        // 4. Stone landing terrace cleanly meeting the WORKS gate outside the chasm coping
        if let gate = scape.worksGate {
            let landing = CGRect(
                x: min(gate.x - 2.2, chasm.minX),
                y: gate.y - 2.0,
                width: max(3.5, (chasm.minX + 5.5) - min(gate.x - 2.2, chasm.minX)),
                height: max(1.8, chasm.minY - (gate.y - 2.0))
            )
            let landingPath = Path { p in
                p.addLines([
                    IsoProjection.project(landing.minX, landing.minY, 0.04),
                    IsoProjection.project(landing.maxX, landing.minY, 0.04),
                    IsoProjection.project(landing.maxX, landing.maxY, 0.04),
                    IsoProjection.project(landing.minX, landing.maxY, 0.04),
                ])
                p.closeSubpath()
            }
            if !spriteAtlas.drawTiledTexture(
                key: "ground.plaza",
                context: &context,
                in: landingPath,
                sample: sample
            ) {
                context.fill(landingPath, with: .color(nightified(DistrictStyle.Civic.plazaTop, sample: sample)))
            }
            context.stroke(
                landingPath,
                with: .color(nightified(CalmCityStyle.ink, sample: sample).opacity(0.24)),
                lineWidth: 0.9
            )
        }

        let copingTone = nightified(DistrictStyle.Civic.limestone, sample: sample)
        let copingInk = nightified(CalmCityStyle.ink, sample: sample).opacity(0.45)
        context.stroke(chasmPath, with: .color(copingInk), style: StrokeStyle(lineWidth: 4.8, lineJoin: .miter))
        context.stroke(chasmPath, with: .color(copingTone), style: StrokeStyle(lineWidth: 3.2, lineJoin: .miter))

        // Stone overlook balustrade along North (minY) and East (maxX) borders
        let postSpacing: CGFloat = 4.0
        let railBaseZ: CGFloat = 0.48
        let railTopZ: CGFloat = 0.72
        let northRailStart = IsoProjection.project(chasm.minX, chasm.minY, railTopZ)
        let northRailEnd = IsoProjection.project(chasm.maxX, chasm.minY, railTopZ)
        let eastRailEnd = IsoProjection.project(chasm.maxX, chasm.maxY, railTopZ)
        let railColor = nightified(DistrictStyle.Civic.trimPaper, sample: sample, attenuation: 0.88)
        let railShadow = nightified(Self.mixed(DistrictStyle.Civic.limestone, CalmCityStyle.ink, 0.25), sample: sample)

        for (p0, p1) in [(northRailStart, northRailEnd), (northRailEnd, eastRailEnd)] {
            stroke(
                context: &context,
                [CGPoint(x: p0.x, y: p0.y + 1.4), CGPoint(x: p1.x, y: p1.y + 1.4)],
                color: railShadow.opacity(0.85),
                width: 1.5
            )
            stroke(context: &context, [p0, p1], color: railColor, width: 1.2)
        }

        let pillarFaces = CityPalette.faceColors(base: DistrictStyle.Civic.limestone, sample: sample, nightAttenuation: 0.92)
        let stepX = max(1, Int((chasm.width / postSpacing).rounded()))
        for i in 0...stepX {
            let px = chasm.minX + chasm.width * CGFloat(i) / CGFloat(stepX)
            box(
                context: &context,
                x: px - 0.22,
                y: chasm.minY - 0.22,
                w: 0.44,
                d: 0.44,
                h: band == .province ? 0.85 : 0.95,
                z0: 0,
                top: pillarFaces.top.color,
                se: pillarFaces.right.color,
                sw: pillarFaces.left.color,
                topStroke: copingInk
            )
            _ = railBaseZ
        }
        let stepY = max(1, Int((chasm.height / postSpacing).rounded()))
        for j in 1...stepY {
            let py = chasm.minY + chasm.height * CGFloat(j) / CGFloat(stepY)
            box(
                context: &context,
                x: chasm.maxX - 0.22,
                y: py - 0.22,
                w: 0.44,
                d: 0.44,
                h: band == .province ? 0.85 : 0.95,
                z0: 0,
                top: pillarFaces.top.color,
                se: pillarFaces.right.color,
                sw: pillarFaces.left.color,
                topStroke: copingInk
            )
        }
    }

    static let annexVents = [CGPoint(x: 4.6, y: 13.2), CGPoint(x: 7.4, y: 13.2)]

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
            let islandKey = onFloatingIsland ? civicIslandSpriteKey(for: plot) : nil
            let siloOffset = civicIslandSiloOffset(for: plot, islandKey: islandKey)
            let stackOffsetX: CGFloat = onFloatingIsland ? (archetype.chimney == nil ? siloOffset.dx : -0.8) : 0
            let stackOffsetY: CGFloat = onFloatingIsland ? (archetype.chimney == nil ? siloOffset.dy : -0.8) : 0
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
                       color: Self.outlineInk, width: 0.8)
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
        queue.enqueue(.init(id: "works-gate", layer: .world, anchor: .init(x: x, y: y, z: 0),
                            sortKey: IsoProjection.sortKey(x: x, y: y),
                            box: CityWorldBox(x: x - 1.6, y: y - 0.25, w: 3.2, d: 0.5, z0: 0, z1: 3.0),
                            screenBounds: bounds)) { ctx in
            for offset: CGFloat in [-1.6, 1.2] {
                civicBox(context: &ctx, x: x + offset, y: y - 0.2, w: 0.4, d: 0.4, bottom: 0, top: 2.6,
                         token: DistrictStyle.Civic.clayBrick, sample: sample, lighting: lighting)
            }
            civicBox(context: &ctx, x: x - 1.6, y: y - 0.25, w: 3.2, d: 0.5, bottom: 2.6, top: 3.0,
                     token: DistrictStyle.Civic.roofSlate, sample: sample, lighting: lighting)
            if band != .province {
                let anchor = IsoProjection.project(x, y + 0.25, 2.8)
                var sign = ctx
                sign.concatenate(CGAffineTransform(translationX: anchor.x, y: anchor.y)
                    .scaledBy(x: 1 / camera.scale, y: 1 / camera.scale))
                let label = sign.resolve(Text("WORKS").font(.caption2.monospaced().weight(.bold)).foregroundStyle(CalmCityStyle.ink.color))
                let size = label.measure(in: CGSize(width: 90, height: 24))
                let plate = CGRect(x: -size.width / 2 - 2, y: -size.height / 2, width: size.width + 4, height: size.height)
                sign.fill(Path(roundedRect: plate, cornerRadius: 2), with: .color(CalmCityStyle.paper.color))
                sign.draw(label, at: .zero, anchor: .center)
            }
        }
        let visibleCPUWaiters = min(pending.count, 24)
        let doubleFile = pending.count > 8
        let queueSpeed = 1.0 + min(1.2, Double(pending.count) * 0.03)
        let tNow = reduceMotion ? 0 : date.timeIntervalSinceReferenceDate
        for i in 0..<visibleCPUWaiters {
            let job = pending[i]
            let laneOffset: CGFloat = doubleFile ? (i.isMultiple(of: 2) ? -0.42 : 0.42) : 0.0
            let row = CGFloat(doubleFile ? (i / 2) : i)
            let qx = x + laneOffset
            let qy = y - (row + 1) * (doubleFile ? 0.92 : 1.15)
            let point = IsoProjection.project(qx, qy, 0.05)
            let showClock = !reduceMotion && ((Int(floor(tNow / 3.0)) + i) % 4 == 0)
            let emote: String? = showClock ? (identity.isOwn(job.user) ? "emote.spark" : "emote.clock") : nil
            queue.enqueue(.init(id: "works-queue-\(job.id)", layer: .world, 
                                anchor: .init(x: qx, y: qy, z: 0.05), sortKey: IsoProjection.sortKey(x: qx, y: qy),
                                screenBounds: Self.humanSpriteBounds(at: point, spriteAtlas: spriteAtlas))) { ctx in
                drawBlob(
                    context: &ctx,
                    at: point,
                    key: job.user,
                    heading: CGSize(width: -1, height: 1),
                    date: date,
                    sample: sample,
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
        plot: CityPlot,
        building: BuildingSpec,
        angle: Angle,
        visibleRect: CGRect,
        cameraScale: CGFloat,
        sample: CityPalette.Sample,
        hideProjectorBox: Bool = false
    ) {
        let roof = (
            x: plot.x + building.ox + building.bw / 2,
            y: plot.y + building.oy + building.bd / 2,
            z: building.h + 0.3
        )
        let apex = IsoProjection.project(roof.x, roof.y, roof.z)
        guard CityRenderPolicies.shouldDrawSearchlight(apex: apex, in: visibleRect) else { return }

        let geometry = CityRenderPolicies.searchlightGeometry(apex: apex, angle: angle, cameraScale: cameraScale)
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

    /// Kaiju energy: stomp dust, cyan dorsal plates scaled by load, and an
    /// atomic beam with a roar shockwave at ≥ 85% load or on click.
    func drawKaijuMoodFX(
        context: inout GraphicsContext,
        pose: CityWhimsy.KaijuPose,
        load: Double,
        roarProgress: Double?,
        time: TimeInterval
    ) {
        let bounds = CityCreatureGeometry.kaijuProjectedBounds(for: pose)
        guard !bounds.isNull, bounds.width > 1 else { return }
        let facing: CGFloat = pose.heading >= 0 ? 1 : -1
        let ground = IsoProjection.project(pose.x, pose.y, 0.05)
        // Stride dust: one puff per footfall, two footfalls per cycle.
        let footfall = Double(pose.step * 2).truncatingRemainder(dividingBy: 1)
        CityWeatherFX.drawArrivalDust(
            context: &context,
            at: CGPoint(x: ground.x + facing * (footfall < 0.5 ? 6 : -4), y: ground.y + 2),
            progress: footfall
        )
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
        let charged = load >= 0.85
        CityWeatherFX.drawDorsalGlow(
            context: &context,
            points: ridge,
            intensity: max(Double(pose.roar), 0.25 + 0.75 * min(1, load)),
            time: time
        )
        // At high load the beam fires on a slow cycle; a click roar fires it now.
        let cycle = time.truncatingRemainder(dividingBy: 9) / 9
        let beamProgress = roarProgress ?? (charged && (reduceMotion || cycle < 0.3) ? (reduceMotion ? 0.4 : cycle / 0.3) : nil)
        guard let beamProgress else { return }
        CityWeatherFX.drawAtomicBeam(
            context: &context,
            mouth: mouth,
            direction: CGVector(dx: facing * IsoProjection.s, dy: IsoProjection.fy * 0.6),
            length: 40 + 50 * CGFloat(min(1, beamProgress * 2)),
            time: time,
            intensity: 1 - beamProgress * 0.5
        )
        CityWeatherFX.drawRoarShockwave(context: &context, center: ground, progress: beamProgress)
    }

    /// Bipedal kaiju assembled from tapered world solids: broad haunches over
    /// bent knees, a hip mass leaning forward into a raised ribcage, a pale
    /// belly slung beneath it, short folded arms, a dorsal crest that grows
    /// from the tail tip to the shoulders, and a browed skull with a tapering
    /// muzzle over a dark maw. Parts paint in world-depth order, so the
    /// silhouette reads the same whichever way the creature patrols.
    func drawKaiju(
        context: inout GraphicsContext,
        pose: CityWhimsy.KaijuPose,
        sample: CityPalette.Sample,
        detail: CityCreatureDetail,
        clay: Bool = false,
        isRoaring: Bool = false,
        date: Date = .distantPast
    ) {
        let heading = pose.heading >= 0 ? CGFloat(1) : -1
        let forward = CGVector(dx: heading, dy: 0)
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

        if !clay {
            let shadowCenter = IsoProjection.project(pose.x, pose.y, 0.02)
            context.fill(
                Path(ellipseIn: CGRect(
                    x: shadowCenter.x - 20,
                    y: shadowCenter.y - 6,
                    width: 40,
                    height: 12
                )),
                with: .color(
                    nightified(CalmCityStyle.ink, sample: sample)
                        .opacity(CityCreatureGeometry.Kaiju.shadowOpacity)
                )
            )
        }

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
        if !clay, detail != .silhouette {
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

    static func searchlightGeometry(apex: CGPoint, angle: Angle, cameraScale: CGFloat) -> CitySearchlightGeometry {
        let radians = angle.radians
        let dx = CGFloat(cos(radians))
        let dy = CGFloat(sin(radians))
        let origin = IsoProjection.project(0, 0, 0)
        let baseTip = IsoProjection.project(dx * 26, dy * 26, 6)
        let baseLeft = IsoProjection.project(dx * 26 - dy * 1.5, dy * 26 + dx * 1.5, 6)
        let tipOffset = CGSize(width: baseTip.x - origin.x, height: baseTip.y - origin.y)
        let halfWidthOffset = CGSize(width: baseLeft.x - baseTip.x, height: baseLeft.y - baseTip.y)
        let baseLength = (tipOffset.width * tipOffset.width + tipOffset.height * tipOffset.height).squareRoot()
        let baseHalfWidth = (halfWidthOffset.width * halfWidthOffset.width + halfWidthOffset.height * halfWidthOffset.height).squareRoot()
        let scale = max(cameraScale, 0.000_001)
        let lengthRatio = min(1, searchlightMaximumScreenLength / (baseLength * scale))
        let widthRatio = min(1, searchlightMaximumScreenHalfWidth / (baseHalfWidth * scale))
        let cappedTipOffset = CGSize(width: tipOffset.width * lengthRatio, height: tipOffset.height * lengthRatio)
        let cappedHalfWidthOffset = CGSize(width: halfWidthOffset.width * widthRatio, height: halfWidthOffset.height * widthRatio)
        let tip = CGPoint(x: apex.x + cappedTipOffset.width, y: apex.y + cappedTipOffset.height)

        return CitySearchlightGeometry(
            tip: tip,
            left: CGPoint(x: tip.x + cappedHalfWidthOffset.width, y: tip.y + cappedHalfWidthOffset.height),
            right: CGPoint(x: tip.x - cappedHalfWidthOffset.width, y: tip.y - cappedHalfWidthOffset.height),
            screenLength: baseLength * lengthRatio * scale,
            screenHalfWidth: baseHalfWidth * widthRatio * scale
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
